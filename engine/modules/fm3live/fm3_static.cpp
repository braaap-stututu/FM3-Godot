#include "fm3_static.h"

#include "core/config/engine.h"

#include "core/io/file_access.h"
#include "core/math/projection.h"
#include "core/object/class_db.h"
#include "core/os/os.h"
#include "servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.h"
#include "servers/rendering/renderer_rd/renderer_scene_render_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/light_storage.h"
#include "servers/rendering/renderer_rd/storage_rd/material_storage.h"
#include "servers/rendering/renderer_rd/storage_rd/texture_storage.h"
#include "servers/rendering/rendering_server_globals.h"

FM3Static *FM3Static::active = nullptr;

static const uint32_t COMMAND_SIZE = 20;
static const int BLEND_CHUNK = 1024; // (blended chunks keep a slot each, drawn empty when culled: fewer, larger ones)

struct Attr {
	int16_t n[4];
	float uv[2], uv2[2], uv23[4];
	uint8_t col[4];
};
static_assert(sizeof(Attr) == 44);

template <class T>
static Span<uint8_t> bytes_of(const LocalVector<T> &v) {
	return Span<uint8_t>((const uint8_t *)v.ptr(), uint64_t(v.size()) * sizeof(T));
}

static RD::Uniform uni(RD::UniformType p_type, int p_binding, RID p_id) {
	RD::Uniform u;
	u.uniform_type = p_type;
	u.binding = p_binding;
	u.append_id(p_id);
	return u;
}

static Variant param(const Ref<ShaderMaterial> &m, const char *name, const Variant &def) {
	const Variant v = m->get_shader_parameter(name);
	return v.get_type() == Variant::NIL ? def : v;
}

static void put3(float *d, const Variant &v, float w) {
	Vector3 a;
	if (v.get_type() == Variant::COLOR) {
		const Color c = v;
		a = Vector3(c.r, c.g, c.b);
	} else {
		a = v;
	}
	d[0] = a.x;
	d[1] = a.y;
	d[2] = a.z;
	d[3] = w;
}

static void put4(float *d, const Variant &v) {
	if (v.get_type() == Variant::COLOR) {
		const Color c = v;
		d[0] = c.r;
		d[1] = c.g;
		d[2] = c.b;
		d[3] = c.a;
		return;
	}
	const Vector4 a = v;
	d[0] = a.x;
	d[1] = a.y;
	d[2] = a.z;
	d[3] = a.w;
}

int FM3Static::add(const Ref<Mesh> &p_mesh, const Transform3D &p_xform, const Ref<ShaderMaterial> &p_mat, int p_mode, bool p_two_sided,
		bool p_car_shadow, int p_layers, int p_cut) {
	ERR_FAIL_COND_V(ready, -1);
	if (p_mesh.is_null() || p_mat.is_null() || p_mesh->get_surface_count() < 1) {
		return -1;
	}
	int cls = -1;
	for (uint32_t i = 0; i < classes.size(); i++) {
		if (classes[i].mode == p_mode && classes[i].two_sided == p_two_sided && classes[i].car_shadow == p_car_shadow && classes[i].cut == p_cut) {
			cls = i;
			break;
		}
	}
	if (cls < 0) {
		Class c;
		c.mode = p_mode;
		c.two_sided = p_two_sided;
		c.car_shadow = p_car_shadow;
		c.cut = p_cut;
		cls = classes.size();
		classes.push_back(c);
	}
	Item it;
	it.mesh = p_mesh;
	it.xform = p_xform;
	it.material = mat_src.size();
	it.layers = p_layers;
	it.node = node_total++;
	it.cls = cls;
	mat_src.push_back(p_mat);
	items.push_back(it);
	return it.node;
}

uint32_t FM3Static::_texture(const Variant &p_tex) {
	const Ref<Texture2D> t = p_tex;
	if (t.is_null()) {
		return 0; // (white)
	}
	const uint32_t *f = tex_index.getptr(t->get_rid());
	if (f) {
		return *f;
	}
	textures.push_back(t);
	tex_index[t->get_rid()] = textures.size(); // (0 is white: the table is one longer than this list)
	return textures.size();
}

void FM3Static::_fill_material(uint32_t p_i) {
	const Ref<ShaderMaterial> &m = mat_src[p_i];
	Mat o = {};
	const char *tn[4] = { "albedo_tex", "tex1", "tex2", "tex3" };
	for (int k = 0; k < 4; k++) {
		o.tex[k] = _texture(m->get_shader_parameter(tn[k]));
	}
	o.tex_b[0] = _texture(m->get_shader_parameter("tex4"));
	o.tex_b[1] = _texture(m->get_shader_parameter("light_tex"));
	uint32_t fl = 0;
	fl |= bool(param(m, "has_lightmap", true)) ? 1 : 0;
	fl |= bool(param(m, "vclr", false)) ? 2 : 0;
	fl |= bool(param(m, "use_vlight", false)) ? 4 : 0;
	fl |= bool(param(m, "clamp_v", false)) ? 8 : 0;
	fl |= bool(param(m, "tree_fade", false)) ? 16 : 0;
	const int cov = int(param(m, "coverage", 0)); // (the game's cut-out: 50 a test at half, 75 whole from 0.75)
	fl |= cov == 50 ? 256 : (cov == 75 ? 512 : 0);
	fl |= bool(param(m, "shldr5_swap", false)) ? 32 : 0;
	fl |= bool(param(m, "use_dlight", false)) ? 64 : 0;
	fl |= bool(param(m, "use_vtint", false)) ? 128 : 0;
	o.tex_b[2] = fl;
	const Vector2 s0 = param(m, "scale0", Vector2(1, 1));
	const Vector2 s1 = param(m, "scale1", Vector2(1, 1));
	const Vector2 s2 = param(m, "scale2", Vector2(1, 1));
	const Vector2 s3 = param(m, "scale3", Vector2(1, 1));
	o.scale01[0] = s0.x;
	o.scale01[1] = s0.y;
	o.scale01[2] = s1.x;
	o.scale01[3] = s1.y;
	o.scale23[0] = s2.x;
	o.scale23[1] = s2.y;
	o.scale23[2] = s3.x;
	o.scale23[3] = s3.y;
	put4(o.rot4, param(m, "rot4", Vector4()));
	put3(o.tint0, param(m, "tint0", Vector3(1, 1, 1)), float(param(m, "relief_k", 0.0)));
	put3(o.tint1, param(m, "tint1", Vector3(1, 1, 1)), float(param(m, "nrm_scale", 1.0)));
	put3(o.tint2, param(m, "tint2", Vector3()), float(param(m, "paint_chan", 0.0)));
	put3(o.add0, param(m, "add0", Vector3()), float(param(m, "grain_mean", 0.5)));
	put3(o.add1, param(m, "add1", Vector3()), float(param(m, "alpha_cut", -1.0)));
	Variant ac = param(m, "albedo_color", Vector4(1, 1, 1, 1));
	if (ac.get_type() == Variant::COLOR) {
		ac = Color(ac).srgb_to_linear(); // (a Color set on a vec4 uniform reaches Godot's shaders in linear light)
	}
	put4(o.color, ac);
	if (m->get_shader_parameter("sky_scale").get_type() != Variant::NIL) { // (fm3_sky.gdshader)
		o.tint0[0] = float(param(m, "sky_scale", 1.0)) * float(param(m, "test_k", 1.0));
		o.tint0[1] = float(param(m, "sky_gain", 0.0)) * float(param(m, "test_k", 1.0));
	}
	o.bias[0] = float(param(m, "tex_bias", 0.0));
	o.bias[1] = float(param(m, "lm_bias", 0.0));
	o.bias[2] = float(param(m, "grain_bias", -1.0));
	o.bias[3] = float(param(m, "gain", 1.0));
	mats[p_i] = o;
}

static uint32_t part1by2(uint32_t x) {
	x &= 0x3ff;
	x = (x | (x << 16)) & 0x30000ff;
	x = (x | (x << 8)) & 0x300f00f;
	x = (x | (x << 4)) & 0x30c30c3;
	x = (x | (x << 2)) & 0x9249249;
	return x;
}

struct TriKey {
	uint32_t key = 0, tri = 0;
	bool operator<(const TriKey &o) const { return key == o.key ? tri < o.tri : key < o.key; }
};

// A triangle by its corners (5 mm), whatever their order, and the node it belongs to (doubles: see build).
struct TriOwner {
	uint64_t key = 0;
	uint32_t node = 0;
	bool operator<(const TriOwner &o) const { return key == o.key ? node < o.node : key < o.key; }
};

static uint64_t corner_key(const float *p) {
	const uint64_t x = uint64_t(int64_t(Math::round(p[0] * 200.0)) + (1 << 20)), y = uint64_t(int64_t(Math::round(p[1] * 200.0)) + (1 << 20)),
				   z = uint64_t(int64_t(Math::round(p[2] * 200.0)) + (1 << 20));
	uint64_t h = x * 0x9E3779B97F4A7C15ull ^ (y * 0xC2B2AE3D27D4EB4Full) ^ (z * 0x165667B19E3779F9ull);
	return (h ^ (h >> 29)) * 0xBF58476D1CE4E5B9ull;
}

static uint8_t unorm8(float x) {
	return uint8_t(CLAMP(x * 255.0f + 0.5f, 0.0f, 255.0f));
}

String FM3Static::build(const String &p_dir, int p_chunk_tris) {
	RD *rd = RD::get_singleton();
	ERR_FAIL_NULL_V(rd, "no RenderingDevice");
	ERR_FAIL_COND_V(ready, "already built");
	LocalVector<float> pos;
	LocalVector<Attr> attr;
	LocalVector<uint32_t> idx;
	LocalVector<LocalVector<Chunk>> per_class;
	per_class.resize(classes.size());
	LocalVector<TriKey> keys;
	uint64_t cone_yes = 0, cone_no = 0;
	for (const Item &it : items) {
		const Array a = it.mesh->surface_get_arrays(0);
		const PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
		const PackedVector3Array n = a[Mesh::ARRAY_NORMAL];
		const PackedVector2Array u = a[Mesh::ARRAY_TEX_UV];
		const PackedVector2Array u2 = a[Mesh::ARRAY_TEX_UV2];
		const PackedColorArray c = a[Mesh::ARRAY_COLOR];
		PackedFloat32Array c0;
		if (a[Mesh::ARRAY_CUSTOM0].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
			c0 = a[Mesh::ARRAY_CUSTOM0];
		}
		const PackedInt32Array ix = a[Mesh::ARRAY_INDEX];
		const int vn = v.size();
		const int tn = (ix.size() ? ix.size() : vn) / 3;
		if (tn == 0) {
			continue;
		}
		const uint32_t v0 = pos.size() / 3;
		const bool identity = it.xform == Transform3D();
		const Basis nb = it.xform.basis.inverse().transposed();
		pos.resize(pos.size() + vn * 3);
		attr.resize(attr.size() + vn);
		float *pp = &pos[v0 * 3];
		Attr *ap = &attr[v0];
		for (int i = 0; i < vn; i++) {
			const Vector3 p = identity ? v[i] : it.xform.xform(v[i]);
			pp[i * 3] = p.x;
			pp[i * 3 + 1] = p.y;
			pp[i * 3 + 2] = p.z;
			Attr &q = ap[i];
			const Vector3 nn = n.size() == vn ? (identity ? n[i] : nb.xform(n[i]).normalized()) : Vector3(0, 1, 0);
			q.n[0] = int16_t(CLAMP(nn.x, -1.0f, 1.0f) * 32767);
			q.n[1] = int16_t(CLAMP(nn.y, -1.0f, 1.0f) * 32767);
			q.n[2] = int16_t(CLAMP(nn.z, -1.0f, 1.0f) * 32767);
			q.n[3] = 0;
			q.uv[0] = u.size() == vn ? u[i].x : 0;
			q.uv[1] = u.size() == vn ? u[i].y : 0;
			q.uv2[0] = u2.size() == vn ? u2[i].x : 0;
			q.uv2[1] = u2.size() == vn ? u2[i].y : 0;
			for (int k = 0; k < 4; k++) {
				q.uv23[k] = c0.size() == vn * 4 ? c0[i * 4 + k] : 0;
			}
			const Color cc = c.size() == vn ? c[i] : Color(1, 1, 1, 1);
			q.col[0] = unorm8(cc.r);
			q.col[1] = unorm8(cc.g);
			q.col[2] = unorm8(cc.b);
			q.col[3] = unorm8(cc.a);
		}
		const int32_t *ixp = ix.size() ? ix.ptr() : nullptr;
		auto vi = [&](int k) { return ixp ? uint32_t(ixp[k]) : uint32_t(k); };
		auto at = [&](uint32_t i) { return Vector3(pp[i * 3], pp[i * 3 + 1], pp[i * 3 + 2]); };
		// the triangles along a space-filling curve, then cut into chunks
		AABB box(at(vi(0)), Vector3());
		for (int k = 1; k < tn * 3; k++) {
			box.expand_to(at(vi(k)));
		}
		const real_t side = MAX(MAX(box.size.x, box.size.y), MAX(box.size.z, real_t(0.001)));
		keys.resize(tn);
		for (int t = 0; t < tn; t++) {
			Vector3 m = (at(vi(t * 3)) + at(vi(t * 3 + 1)) + at(vi(t * 3 + 2))) / 3.0;
			m = (m - box.position) / side * 1023.0;
			keys[t].key = part1by2(uint32_t(m.x)) | (part1by2(uint32_t(m.y)) << 1) | (part1by2(uint32_t(m.z)) << 2);
			keys[t].tri = t;
		}
		keys.sort();
		const int step = classes[it.cls].cut == 3 ? BLEND_CHUNK : p_chunk_tris;
		for (int t0 = 0; t0 < tn; t0 += step) {
			const int t1 = MIN(tn, t0 + step);
			Chunk ch = {};
			ch.first_index = idx.size();
			ch.index_count = (t1 - t0) * 3;
			ch.material = it.material;
			ch.cls = it.cls;
			ch.node = it.node;
			ch.layers = it.layers | (classes[it.cls].cut == 4 ? 0x80000000u : 0);
			AABB cb;
			for (int t = t0; t < t1; t++) {
				for (int k = 0; k < 3; k++) {
					const uint32_t i = vi(keys[t].tri * 3 + k);
					idx.push_back(v0 + i);
					if (t == t0 && k == 0) {
						cb = AABB(at(i), Vector3());
					} else {
						cb.expand_to(at(i));
					}
				}
			}
			const Vector3 ce = cb.get_center();
			real_t r2 = 0;
			for (uint32_t k = ch.first_index; k < idx.size(); k++) {
				r2 = MAX(r2, ce.distance_squared_to(at(idx[k] - v0)));
			}
			ch.sphere[0] = ce.x;
			ch.sphere[1] = ce.y;
			ch.sphere[2] = ce.z;
			ch.sphere[3] = Math::sqrt(r2) + 0.01;
			// (2026-12-16) the normal cone: the triangles' winding normals, their mean direction and widest angle from it
			ch.cone[3] = NO_CONE;
			const Class &cc = classes[it.cls];
			if (!cc.two_sided && cc.cut != 3 && cc.cut != 4) {
				Vector3 sum;
				for (int t = t0; t < t1; t++) {
					const uint32_t i0 = vi(keys[t].tri * 3), i1 = vi(keys[t].tri * 3 + 1), i2 = vi(keys[t].tri * 3 + 2);
					Vector3 g = (at(i1) - at(i0)).cross(at(i2) - at(i0));
					const real_t gl = g.length();
					if (gl < 1e-9) {
						continue;
					}
					g /= gl;
					sum += g;
					Vector3 vn;
					for (uint32_t k : { i0, i1, i2 }) {
						vn += Vector3(ap[k].n[0], ap[k].n[1], ap[k].n[2]);
					}
					const real_t dd = g.dot(vn);
					cone_yes += dd > 0 ? 1 : 0;
					cone_no += dd < 0 ? 1 : 0;
				}
				if (sum.length() > 1e-6) {
					const Vector3 ax = sum.normalized();
					real_t a = 0;
					for (int t = t0; t < t1; t++) {
						const uint32_t i0 = vi(keys[t].tri * 3), i1 = vi(keys[t].tri * 3 + 1), i2 = vi(keys[t].tri * 3 + 2);
						const Vector3 g = (at(i1) - at(i0)).cross(at(i2) - at(i0));
						if (g.length() >= 1e-9) {
							a = MAX(a, Math::acos(CLAMP(ax.dot(g.normalized()), real_t(-1), real_t(1))));
						}
					}
					if (a < 1.40) { // (wider than ~80 degrees: never all turned away together)
						ch.cone[0] = ax.x;
						ch.cone[1] = ax.y;
						ch.cone[2] = ax.z;
						ch.cone[3] = a;
					}
				}
			}
			per_class[it.cls].push_back(ch);
		}
	}
	if (idx.is_empty()) {
		return "nothing to draw";
	}
	// (the winding normals are front faces' if they mostly agree with the vertex normals; else they all turn round)
	cone_agree = (cone_yes + cone_no) ? double(cone_yes) / double(cone_yes + cone_no) : 1.0;
	cone_chunks = 0;
	for (LocalVector<Chunk> &pc : per_class) {
		for (Chunk &ch : pc) {
			if (ch.cone[3] < NO_CONE) {
				cone_chunks++;
				if (cone_agree < 0.5) {
					for (int k = 0; k < 3; k++) {
						ch.cone[k] = -ch.cone[k];
					}
				}
			}
		}
	}
	// Doubles (2026-12-12): FM3's tracks hold some surfaces twice in one place in two versions (parked cars, tyre walls, flags,
	// a house). The last drawn shows, but the GPU writes the draws of a distance bin in any order, so they would flicker:
	// a node gets a rank above every earlier node it shares a triangle with, and draw_vert.glsl moves it that many tiny
	// steps nearer. Blended surfaces lie above them all.
	LocalVector<uint8_t> rank;
	rank.resize(node_total);
	memset(rank.ptr(), 0, rank.size());
	{
		LocalVector<TriOwner> tri;
		tri.reserve(idx.size() / 3);
		for (uint32_t c = 0; c < classes.size(); c++) {
			if (classes[c].cut >= 3) {
				continue;
			}
			for (const Chunk &ch : per_class[c]) {
				for (uint32_t k = ch.first_index; k < ch.first_index + ch.index_count; k += 3) {
					TriOwner t;
					t.key = corner_key(&pos[idx[k] * 3]) + corner_key(&pos[idx[k + 1] * 3]) + corner_key(&pos[idx[k + 2] * 3]);
					t.node = ch.node;
					tri.push_back(t);
				}
			}
		}
		tri.sort();
		LocalVector<TriKey> pairs; // (key: the later node, tri: the earlier one)
		for (uint32_t i = 1; i < tri.size(); i++) {
			if (tri[i].key == tri[i - 1].key && tri[i].node != tri[i - 1].node) {
				TriKey p;
				p.key = tri[i].node;
				p.tri = tri[i - 1].node;
				pairs.push_back(p);
			}
		}
		pairs.sort();
		for (const TriKey &p : pairs) {
			rank[p.key] = MAX(rank[p.key], uint8_t(MIN(100, rank[p.tri] + 1)));
		}
		doubles = pairs.size();
	}
	for (uint32_t c = 0; c < classes.size(); c++) {
		for (Chunk &ch : per_class[c]) {
			ch.layers = (ch.layers & 0x80ffffffu) | (uint32_t(classes[c].cut == 3 ? 120 : rank[ch.node]) << 24);
		}
	}
	const String oa = OS::get_singleton()->get_environment("FM3_STATIC_OCC_AREA"); // (tests)
	const float occ_area = oa.is_empty() ? 1.0f : float(oa.to_float());
	LocalVector<uint32_t> occ_idx;
	occ_chunks.clear();
	occ_tris = 0;
	for (int side = 0; side < 2; side++) {
		occ_first[side] = occ_chunks.size();
		for (uint32_t c = 0; c < classes.size(); c++) {
			if (classes[c].cut != 0 || int(classes[c].two_sided) != side) {
				continue;
			}
			for (const Chunk &ch : per_class[c]) {
				Chunk o = ch;
				o.first_index = occ_idx.size();
				for (uint32_t k = ch.first_index; k < ch.first_index + ch.index_count; k += 3) {
					const float *a = &pos[idx[k] * 3], *b = &pos[idx[k + 1] * 3], *d = &pos[idx[k + 2] * 3];
					const Vector3 p0(a[0], a[1], a[2]);
					if ((Vector3(b[0], b[1], b[2]) - p0).cross(Vector3(d[0], d[1], d[2]) - p0).length() * 0.5 >= occ_area) {
						occ_idx.push_back(idx[k]);
						occ_idx.push_back(idx[k + 1]);
						occ_idx.push_back(idx[k + 2]);
					}
				}
				o.index_count = occ_idx.size() - o.first_index;
				if (o.index_count == 0) {
					continue;
				}
				o.cls = side;
				o.base = occ_first[side];
				occ_chunks.push_back(o);
			}
		}
		occ_count[side] = occ_chunks.size() - occ_first[side];
	}
	occ_tris = occ_idx.size() / 3;
	for (uint32_t c = 0; c < classes.size(); c++) {
		classes[c].first_chunk = chunks.size();
		classes[c].chunk_count = per_class[c].size();
		for (Chunk &ch : per_class[c]) {
			ch.base = classes[c].first_chunk * BINS;
			ch.pad = classes[c].chunk_count; // (each bin has room for the whole class)
			if (classes[c].cut == 3) {
				ch.base += chunks.size() - classes[c].first_chunk; // (its own slot, always written)
				ch.pad = 0;
			}
			chunks.push_back(ch);
		}
	}
	mats.resize(mat_src.size());
	for (uint32_t i = 0; i < mats.size(); i++) {
		_fill_material(i);
	}
	vertex_total = pos.size() / 3;
	index_total = idx.size();
	items.clear();

	vbuf_pos = rd->vertex_buffer_create(pos.size() * 4, bytes_of(pos));
	vbuf_attr = rd->vertex_buffer_create(attr.size() * sizeof(Attr), bytes_of(attr));
	ibuf = rd->index_buffer_create(idx.size(), RD::INDEX_BUFFER_FORMAT_UINT32, bytes_of(idx));
	iarray = rd->index_array_create(ibuf, 0, idx.size());
	Vector<RD::VertexAttribute> va;
	const RD::DataFormat fm[6] = { RD::DATA_FORMAT_R32G32B32_SFLOAT, RD::DATA_FORMAT_R16G16B16A16_SNORM, RD::DATA_FORMAT_R32G32_SFLOAT,
		RD::DATA_FORMAT_R32G32_SFLOAT, RD::DATA_FORMAT_R32G32B32A32_SFLOAT, RD::DATA_FORMAT_R8G8B8A8_UNORM };
	const uint32_t of[6] = { 0, 0, 8, 16, 24, 40 };
	Vector<RID> src;
	for (int i = 0; i < 6; i++) {
		RD::VertexAttribute d;
		d.location = i;
		d.offset = of[i];
		d.format = fm[i];
		d.stride = i == 0 ? 12 : sizeof(Attr);
		va.push_back(d);
		src.push_back(i == 0 ? vbuf_pos : vbuf_attr);
	}
	vformat = rd->vertex_format_create(va);
	varray = rd->vertex_array_create(vertex_total, vformat, src);
	if (!occ_chunks.is_empty()) {
		occ_ibuf = rd->index_buffer_create(occ_idx.size(), RD::INDEX_BUFFER_FORMAT_UINT32, bytes_of(occ_idx));
		occ_iarray = rd->index_array_create(occ_ibuf, 0, occ_idx.size());
		occ_chunk_buf = rd->storage_buffer_create(occ_chunks.size() * sizeof(Chunk), bytes_of(occ_chunks));
		Vector<RD::VertexAttribute> ov;
		ov.push_back(va[0]);
		occ_vformat = rd->vertex_format_create(ov);
		occ_varray = rd->vertex_array_create(vertex_total, occ_vformat, { vbuf_pos });
	}
	chunk_buf = rd->storage_buffer_create(chunks.size() * sizeof(Chunk), bytes_of(chunks));
	{
		LocalVector<uint32_t> tab;
		max_room = 0;
		for (const Class &cl : classes) {
			const uint32_t room = cl.cut == 3 ? 0 : cl.chunk_count;
			tab.push_back(cl.first_chunk * BINS);
			tab.push_back(room);
			max_room = MAX(max_room, room);
		}
		class_tab = rd->storage_buffer_create(tab.size() * 4, Span<uint8_t>((const uint8_t *)tab.ptr(), tab.size() * 4));
	}
	mat_buf = rd->storage_buffer_create(mats.size() * sizeof(Mat), bytes_of(mats));
	hidden.resize(node_total / 32 + 1);
	memset(hidden.ptr(), 0, hidden.size() * 4);
	hidden_buf = rd->storage_buffer_create(hidden.size() * 4, bytes_of(hidden));
	{
		LocalVector<float> rg;
		rg.resize((node_total + 1) * 8);
		memset(rg.ptr(), 0, rg.size() * 4);
		for (int i = 0; i + 5 <= ranges_in.size(); i += 5) {
			// (5 floats a node in node order)
			const int n = i / 5;
			if (n >= int(node_total)) {
				break;
			}
			for (int k = 0; k < 4; k++) {
				rg[n * 8 + k] = ranges_in[i + k];
			}
			rg[n * 8 + 4] = ranges_in[i + 4];
		}
		range_buf = rd->storage_buffer_create(rg.size() * 4, Span<uint8_t>((const uint8_t *)rg.ptr(), rg.size() * 4));
	}

	RD::SamplerState ss;
	ss.mag_filter = RD::SAMPLER_FILTER_LINEAR;
	ss.min_filter = RD::SAMPLER_FILTER_LINEAR;
	ss.mip_filter = RD::SAMPLER_FILTER_LINEAR;
	ss.repeat_u = RD::SAMPLER_REPEAT_MODE_REPEAT;
	ss.repeat_v = RD::SAMPLER_REPEAT_MODE_REPEAT;
	ss.repeat_w = RD::SAMPLER_REPEAT_MODE_REPEAT;
	ss.use_anisotropy = true;
	const String an = OS::get_singleton()->get_environment("FM3_STATIC_ANISO"); // (tests)
	ss.anisotropy_max = an.is_empty() ? 16.0f : float(an.to_float());
	ss.use_anisotropy = ss.anisotropy_max > 1.0f;
	sampler = rd->sampler_create(ss);
	RD::SamplerState sh;
	sh.mag_filter = RD::SAMPLER_FILTER_LINEAR;
	sh.min_filter = RD::SAMPLER_FILTER_LINEAR;
	sh.enable_compare = true;
	sh.compare_op = RD::COMPARE_OP_GREATER;
	shadow_sampler = rd->sampler_create(sh);

	if (!_compile(p_dir)) {
		const String e = last_error;
		_free_gpu();
		return e;
	}
	ready = true;
	return "";
}

bool FM3Static::_compile(const String &p_dir) {
	RD *rd = RD::get_singleton();
	const uint32_t tex_n = textures.size() + 1;
	const String head = "#version 450\n#extension GL_EXT_nonuniform_qualifier : require\n#extension GL_EXT_samplerless_texture_functions : require\n#define TEX_COUNT " + itos(tex_n) +
			"\n#define BINS " + itos(BINS) + "\n#define MAX_DIR_LIGHTS " + itos(RendererRD::LightStorage::get_singleton()->get_max_directional_lights()) + "\n";
	String defs; // (tests: FM3_STATIC_DEFS="NAME,NAME2=3")
	for (const String &d : OS::get_singleton()->get_environment("FM3_STATIC_DEFS").split(",", false)) {
		defs += "#define " + d.replace_first("=", " ") + "\n";
	}
	const String common = defs + FileAccess::get_file_as_string(p_dir.path_join("common.glsl"));
	for (int level = 0; level < 2; level++) {
		Vector<RD::ShaderStageSPIRVData> hs;
		if (!_spirv(RD::SHADER_STAGE_COMPUTE, p_dir, { "hiz.glsl" }, "#define LEVEL " + itos(level) + "\n", hs)) {
			return false;
		}
		(level ? hiz_shader1 : hiz_shader0) = rd->shader_create_from_spirv(hs, "fm3_static_hiz");
		(level ? hiz_pipeline1 : hiz_pipeline0) = rd->compute_pipeline_create(level ? hiz_shader1 : hiz_shader0);
	}
	Vector<RD::ShaderStageSPIRVData> oc, od;
	if (!_spirv(RD::SHADER_STAGE_COMPUTE, p_dir, { "common.glsl", "occ_cull.glsl" }, "", oc) ||
			!_spirv(RD::SHADER_STAGE_VERTEX, p_dir, { "common.glsl", "occ_vert.glsl" }, "", od) ||
			!_spirv(RD::SHADER_STAGE_FRAGMENT, p_dir, { "occ_frag.glsl" }, "", od)) {
		return false;
	}
	occ_cull_shader = rd->shader_create_from_spirv(oc, "fm3_static_occ_cull");
	occ_cull_pipeline = rd->compute_pipeline_create(occ_cull_shader);
	occ_shader = rd->shader_create_from_spirv(od, "fm3_static_occ");
	const String occl = FileAccess::get_file_as_string(p_dir.path_join("occlusion.glsl"));
	auto stage = [&](RD::ShaderStage p_stage, const String &p_file, Vector<RD::ShaderStageSPIRVData> &r_out, const String &p_defs = String()) {
		String err;
		RD::ShaderStageSPIRVData d;
		d.shader_stage = p_stage;
		d.spirv = rd->shader_compile_spirv_from_source(p_stage, head + p_defs + common + (p_file == "cull.glsl" ? occl : String()) + FileAccess::get_file_as_string(p_dir.path_join(p_file)),
				RD::SHADER_LANGUAGE_GLSL, &err);
		if (d.spirv.is_empty()) {
			last_error = p_file + ": " + (err.is_empty() ? String("no SPIR-V") : err);
			return false;
		}
		r_out.push_back(d);
		return true;
	};
	Vector<RD::ShaderStageSPIRVData> cs, ds;
	if (!stage(RD::SHADER_STAGE_COMPUTE, "cull.glsl", cs) || !stage(RD::SHADER_STAGE_VERTEX, "draw_vert.glsl", ds) ||
			!stage(RD::SHADER_STAGE_FRAGMENT, "draw_frag.glsl", ds)) {
		return false;
	}
	Vector<RD::ShaderStageSPIRVData> zs; // (depth only)
	if (!stage(RD::SHADER_STAGE_VERTEX, "draw_vert.glsl", zs) || !stage(RD::SHADER_STAGE_FRAGMENT, "depth_frag.glsl", zs)) {
		return false;
	}
	// (the cut-outs write their own sample mask: a shader of their own, a solid surface's must not name it)
	Vector<RD::ShaderStageSPIRVData> ms;
	if (!stage(RD::SHADER_STAGE_VERTEX, "draw_vert.glsl", ms) || !stage(RD::SHADER_STAGE_FRAGMENT, "draw_frag.glsl", ms, "#define SAMPLE_MASK\n")) {
		return false;
	}
	mask_shader = rd->shader_create_from_spirv(ms, "fm3_static_mask");
	depth_shader = rd->shader_create_from_spirv(zs, "fm3_static_depth");
	cull_shader = rd->shader_create_from_spirv(cs, "fm3_static_cull");
	draw_shader = rd->shader_create_from_spirv(ds, "fm3_static_draw");
	if (cull_shader.is_null() || draw_shader.is_null() || mask_shader.is_null()) {
		last_error = "shader_create_from_spirv failed";
		return false;
	}
	cull_pipeline = rd->compute_pipeline_create(cull_shader);
	{
		Vector<RD::ShaderStageSPIRVData> ks;
		if (!stage(RD::SHADER_STAGE_COMPUTE, "compact.glsl", ks)) {
			return false;
		}
		compact_shader = rd->shader_create_from_spirv(ks, "fm3_static_compact");
		compact_pipeline = rd->compute_pipeline_create(compact_shader);
	}
	RendererRD::TextureStorage *ts = RendererRD::TextureStorage::get_singleton();
	const RID white = ts->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_WHITE);
	RD::Uniform u;
	u.uniform_type = RD::UNIFORM_TYPE_TEXTURE;
	u.binding = 0;
	u.append_id(white);
	for (const Ref<Texture2D> &t : textures) {
		const RID r = ts->texture_get_rd_texture(t->get_rid());
		u.append_id(r.is_valid() ? r : white);
	}
	Vector<RD::Uniform> us;
	us.push_back(u);
	tex_set = rd->uniform_set_create(us, draw_shader, 1);
	if (tex_set.is_null()) {
		last_error = "the texture table (" + itos(tex_n) + ") was refused";
		return false;
	}
	return true;
}

static RD::PipelineSpecializationConstant spec(int p_id, bool p_bool, int p_value) {
	RD::PipelineSpecializationConstant k;
	k.constant_id = p_id;
	if (p_bool) {
		k.type = RD::PIPELINE_SPECIALIZATION_CONSTANT_TYPE_BOOL;
		k.bool_value = p_value != 0;
	} else {
		k.type = RD::PIPELINE_SPECIALIZATION_CONSTANT_TYPE_INT;
		k.int_value = p_value;
	}
	return k;
}

// p_pass: 0 colour and depth, 1 depth alone (the prepass), 2 colour where the depth is equal (after it).
RID FM3Static::_pipeline(uint32_t p_cls, RD::FramebufferFormatID p_fmt, bool p_reverse_cull, int p_pass) {
	// (p_pass: 0 the colour, 1 the solid's depth prepass, 2 the solid at equal depth after it, 3 the cut-outs' own depth, 4 them at equal depth)
	const uint64_t key = (uint64_t(p_fmt) << 24) | (uint64_t(p_cls) << 4) | (uint64_t(p_pass) << 1) | (p_reverse_cull ? 1 : 0);
	const RID *f = pipelines.getptr(key);
	if (f) {
		return *f;
	}
	const Class &c = classes[p_cls];
	RD *rd = RD::get_singleton();
	RD::PipelineRasterizationState rs;
	rs.cull_mode = c.two_sided ? RD::POLYGON_CULL_DISABLED : (p_reverse_cull ? RD::POLYGON_CULL_FRONT : RD::POLYGON_CULL_BACK);
	RD::PipelineMultisampleState ms; // (no alpha to coverage: the cut-outs' shader writes the sample mask itself)
	ms.sample_count = rd->framebuffer_format_get_texture_samples(p_fmt, 0);
	RD::PipelineDepthStencilState dss;
	dss.enable_depth_test = true;
	dss.enable_depth_write = true;
	dss.depth_compare_operator = RD::COMPARE_OP_GREATER_OR_EQUAL; // (reversed depth)
	if (c.cut == 3) {
		dss.enable_depth_write = false;
	} else if ((p_pass == 2 && c.cut == 0) || p_pass == 4) {
		dss.enable_depth_write = false;
		dss.depth_compare_operator = RD::COMPARE_OP_EQUAL;
	}
	RD::PipelineColorBlendState bs = RD::PipelineColorBlendState::create_disabled(3);
	if (c.cut == 3) { // (as Godot's blend_mix)
		RD::PipelineColorBlendState::Attachment at = bs.attachments[0];
		at.enable_blend = true;
		at.src_color_blend_factor = RD::BLEND_FACTOR_SRC_ALPHA;
		at.dst_color_blend_factor = RD::BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
		at.src_alpha_blend_factor = RD::BLEND_FACTOR_ONE;
		at.dst_alpha_blend_factor = RD::BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
		bs.attachments.write[0] = at;
	}
	if (p_pass == 1 || p_pass == 3) {
		for (int i = 0; i < 3; i++) {
			RD::PipelineColorBlendState::Attachment at = bs.attachments[i];
			at.write_r = at.write_g = at.write_b = at.write_a = false;
			bs.attachments.write[i] = at;
		}
	}
	Vector<RD::PipelineSpecializationConstant> sc;
	sc.push_back(spec(0, false, c.mode));
	sc.push_back(spec(1, true, c.two_sided));
	sc.push_back(spec(2, true, c.car_shadow));
	sc.push_back(spec(3, false, c.cut));
	sc.push_back(spec(4, true, p_pass == 3));
	const RID p = rd->render_pipeline_create(p_pass == 1 ? depth_shader : (c.cut == 2 ? mask_shader : draw_shader), p_fmt, vformat, RD::RENDER_PRIMITIVE_TRIANGLES, rs, ms, dss, bs, 0, 0,
			p_pass == 1 ? Vector<RD::PipelineSpecializationConstant>() : sc);
	pipelines[key] = p;
	return p;
}

void FM3Static::_hook_cull(RenderDataRD *p_rd, bool p_reverse_cull) {
	if (active) {
		active->_cull(p_rd);
	}
}

// This frame's occluders of a view into its small depth, then its reductions (before the culling that reads them).
void FM3Static::_occluders(Slot &s) {
	RD *rd = RD::get_singleton();
	if (s.occ_cmd.is_null()) {
		s.occ_cmd = rd->storage_buffer_create(occ_chunks.size() * COMMAND_SIZE, Span<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
		s.occ_counts = rd->storage_buffer_create(8, Span<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
		Vector<RD::Uniform> us;
		us.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, occ_chunk_buf));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, hidden_buf));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, s.occ_cmd));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, s.occ_counts));
		s.occ_cull_set = rd->uniform_set_create(us, occ_cull_shader, 0);
		Vector<RD::Uniform> ds;
		ds.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub));
		s.occ_draw_set = rd->uniform_set_create(ds, occ_shader, 0);
	}
	rd->buffer_clear(s.occ_counts, 0, 8);
	RD::ComputeListID cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, occ_cull_pipeline);
	rd->compute_list_bind_uniform_set(cl, s.occ_cull_set, 0);
	rd->compute_list_dispatch(cl, (occ_chunks.size() + 63) / 64, 1, 1);
	rd->compute_list_end();

	const RD::FramebufferFormatID fmt = rd->framebuffer_get_format(s.occ_fb);
	RD::DrawListID dl = rd->draw_list_begin(s.occ_fb, RD::DRAW_CLEAR_ALL, Vector<Color>(), 0.0f);
	for (int side = 0; side < 2; side++) {
		if (occ_count[side] == 0) {
			continue;
		}
		const uint64_t key = (uint64_t(fmt) << 1) | side;
		const RID *pf = occ_pipelines.getptr(key);
		if (!pf) {
			RD::PipelineRasterizationState rs;
			rs.cull_mode = side ? RD::POLYGON_CULL_DISABLED : RD::POLYGON_CULL_BACK;
			RD::PipelineDepthStencilState dss;
			dss.enable_depth_test = true;
			dss.enable_depth_write = true;
			dss.depth_compare_operator = RD::COMPARE_OP_GREATER_OR_EQUAL;
			occ_pipelines[key] = rd->render_pipeline_create(occ_shader, fmt, occ_vformat, RD::RENDER_PRIMITIVE_TRIANGLES, rs, RD::PipelineMultisampleState(), dss,
					RD::PipelineColorBlendState());
			pf = occ_pipelines.getptr(key);
		}
		if (pf->is_null()) {
			continue;
		}
		rd->draw_list_bind_render_pipeline(dl, *pf);
		rd->draw_list_bind_uniform_set(dl, s.occ_draw_set, 0);
		rd->draw_list_bind_vertex_array(dl, occ_varray);
		rd->draw_list_bind_index_array(dl, occ_iarray);
		rd->draw_list_draw_indexed_indirect_count(dl, s.occ_cmd, occ_first[side] * COMMAND_SIZE, s.occ_counts, side * 4, occ_count[side], COMMAND_SIZE);
	}
	rd->draw_list_end();

	const uint32_t w = (s.hiz_size.x + 7) / 8, h = (s.hiz_size.y + 7) / 8;
	cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, hiz_pipeline0);
	rd->compute_list_bind_uniform_set(cl, s.hiz_set0, 0);
	rd->compute_list_dispatch(cl, (w + 7) / 8, (h + 7) / 8, 1);
	rd->compute_list_add_barrier(cl);
	rd->compute_list_bind_compute_pipeline(cl, hiz_pipeline1);
	rd->compute_list_bind_uniform_set(cl, s.hiz_set1, 0);
	rd->compute_list_dispatch(cl, (w + 63) / 64, (h + 63) / 64, 1);
	rd->compute_list_end();
}

void FM3Static::_slot_free(Slot &s) {
	RD *rd = RD::get_singleton();
	for (RID *r : { &s.view_ub, &s.commands, &s.counts, &s.merged, &s.totals, &s.people_cmd, &s.people_vis, &s.occ_fb, &s.occ_depth, &s.occ_cmd, &s.occ_counts, &s.hiz0, &s.hiz1 }) { // (the sets go with them)
		if (r->is_valid()) {
			rd->free_rid(*r);
			*r = RID();
		}
	}
}

void FM3Static::_hook_draw(int64_t p_list, RID p_fb, RenderDataRD *p_rd, bool p_reverse_cull) {
	if (active) {
		active->_draw(p_list, p_fb, p_reverse_cull);
	}
}

void FM3Static::_cull(RenderDataRD *p_rd) {
	cur_slot = -1;
	if (!ready || !enabled) {
		return;
	}
	_flush_uploads();
	RD *rd = RD::get_singleton();
	const uint64_t frame = RSG::rasterizer->get_frame_number();
	const ObjectID owner = p_rd->render_buffers->get_instance_id();
	RendererRD::LightStorage *ls = RendererRD::LightStorage::get_singleton();
	RID shadow = ls->directional_shadow_get_texture();
	if (shadow.is_null()) {
		shadow = RendererRD::TextureStorage::get_singleton()->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_DEPTH);
	}
	const RID lights = ls->get_directional_light_buffer();
	int si = -1;
	for (uint32_t i = 0; i < slots.size(); i++) {
		if (slots[i].owner == owner) {
			si = i;
		}
	}
	if (si < 0) { // (a new view; those whose view is gone are freed)
		for (int i = int(slots.size()) - 1; i >= 0; i--) {
			if (ObjectDB::get_instance(slots[i].owner) == nullptr) {
				_slot_free(slots[i]);
				slots.remove_at_unordered(i);
			}
		}
		Slot s;
		s.owner = owner;
		s.view_ub = rd->uniform_buffer_create(sizeof(View));
		s.commands = rd->storage_buffer_create(chunks.size() * BINS * COMMAND_SIZE, Span<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
		s.counts = rd->storage_buffer_create((classes.size() * BINS + 2) * 4, Span<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
		s.merged = rd->storage_buffer_create(chunks.size() * BINS * COMMAND_SIZE, Span<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
		s.totals = rd->storage_buffer_create(MAX(classes.size(), 1u) * 4, Span<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
		si = slots.size();
		slots.push_back(s);
	}
	Slot &s = slots[si];
	// the view's reduced depth (occlusion.glsl): large views with MSAA alone
	const Size2i vsize = p_rd->render_buffers->get_internal_size();
	const bool can_hiz = vsize.x >= 512 && !occ_chunks.is_empty();
	if (s.hiz_size != (can_hiz ? vsize : Size2i(-1, -1))) {
		for (RID *r : { &s.occ_fb, &s.occ_depth, &s.hiz0, &s.hiz1 }) { // (their uniform sets go with them)
			if (r->is_valid()) {
				rd->free_rid(*r);
				*r = RID();
			}
		}
		for (RID *r : { &s.cull_set, &s.people_cull_set }) {
			if (r->is_valid() && rd->uniform_set_is_valid(*r)) {
				rd->free_rid(*r);
			}
			*r = RID();
		}
		s.hiz_size = can_hiz ? vsize : Size2i(-1, -1);
		if (can_hiz) {
			RD::TextureFormat tf;
			tf.format = RD::DATA_FORMAT_R32_SFLOAT;
			tf.usage_bits = RD::TEXTURE_USAGE_STORAGE_BIT | RD::TEXTURE_USAGE_SAMPLING_BIT;
			tf.width = (vsize.x + 7) / 8;
			tf.height = (vsize.y + 7) / 8;
			s.hiz0 = rd->texture_create(tf, RD::TextureView());
			tf.width = (tf.width + 7) / 8;
			tf.height = (tf.height + 7) / 8;
			s.hiz1 = rd->texture_create(tf, RD::TextureView());
			Vector<RD::Uniform> a, b;
			RD::TextureFormat df;
			df.format = RD::DATA_FORMAT_D32_SFLOAT;
			df.usage_bits = RD::TEXTURE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | RD::TEXTURE_USAGE_SAMPLING_BIT;
			df.width = (vsize.x + 7) / 8;
			df.height = (vsize.y + 7) / 8;
			s.occ_depth = rd->texture_create(df, RD::TextureView());
			s.occ_fb = rd->framebuffer_create({ s.occ_depth });
			a.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 0, s.occ_depth));
			a.push_back(uni(RD::UNIFORM_TYPE_IMAGE, 1, s.hiz0));
			s.hiz_set0 = rd->uniform_set_create(a, hiz_shader0, 0);
			b.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 0, s.hiz0));
			b.push_back(uni(RD::UNIFORM_TYPE_IMAGE, 1, s.hiz1));
			s.hiz_set1 = rd->uniform_set_create(b, hiz_shader1, 0);
		}
	}
	if (hiz_none.is_null()) {
		RD::TextureFormat tf;
		tf.format = RD::DATA_FORMAT_R32_SFLOAT;
		tf.usage_bits = RD::TEXTURE_USAGE_STORAGE_BIT | RD::TEXTURE_USAGE_SAMPLING_BIT;
		tf.width = 1;
		tf.height = 1;
		hiz_none = rd->texture_create(tf, RD::TextureView());
	}
	if (s.cull_set.is_null()) {
		Vector<RD::Uniform> us;
		us.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, chunk_buf));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, hidden_buf));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, s.commands));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, s.counts));
		us.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 8, can_hiz ? s.hiz0 : hiz_none));
		us.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 9, can_hiz ? s.hiz1 : hiz_none));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 10, range_buf));
		s.cull_set = rd->uniform_set_create(us, cull_shader, 0);
		Vector<RD::Uniform> ks;
		ks.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub)); // (common.glsl's block: the set must name it)
		ks.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, class_tab));
		ks.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, s.commands));
		ks.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, s.counts));
		ks.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, s.merged));
		ks.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 5, s.totals));
		s.compact_set = rd->uniform_set_create(ks, compact_shader, 0);
		if (s.depth_set.is_valid() && rd->uniform_set_is_valid(s.depth_set)) {
			rd->free_rid(s.depth_set);
		}
		Vector<RD::Uniform> zs;
		zs.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub));
		zs.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, chunk_buf));
		s.depth_set = rd->uniform_set_create(zs, depth_shader, 0);
	}
	if (s.draw_set.is_null() || !rd->uniform_set_is_valid(s.draw_set) || s.shadow_tex != shadow || s.light_buf != lights) {
		if (s.draw_set.is_valid() && rd->uniform_set_is_valid(s.draw_set)) {
			rd->free_rid(s.draw_set);
		}
		Vector<RD::Uniform> us;
		us.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, chunk_buf));
		us.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 5, mat_buf));
		us.push_back(uni(RD::UNIFORM_TYPE_SAMPLER, 6, sampler));
		us.push_back(uni(RD::UNIFORM_TYPE_SAMPLER, 7, shadow_sampler));
		us.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 8, shadow));
		us.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 9, lights));
		s.draw_set = rd->uniform_set_create(us, draw_shader, 0);
		s.shadow_tex = shadow;
		s.light_buf = lights;
	}
	if (s.cull_set.is_null() || s.draw_set.is_null()) {
		return;
	}

	View v = globals;
	const RenderSceneDataRD *sd = p_rd->scene_data;
	Projection corr;
	corr.set_depth_correction(sd->flip_y);
	corr.add_jitter_offset(sd->taa_jitter);
	const Projection proj = corr * sd->cam_projection;
	RendererRD::MaterialStorage::store_camera(proj, v.projection);
	RendererRD::MaterialStorage::store_transform(sd->cam_transform.affine_inverse(), v.view);
	const Vector3 eye = sd->cam_transform.origin;
	v.cam[0] = eye.x;
	v.cam[1] = eye.y;
	v.cam[2] = eye.z;
	v.cam[3] = p_rd->render_buffers.is_valid() ? p_rd->render_buffers->get_luminance_multiplier() : 1.0;
	const Vector<Plane> pl = sd->cam_projection.get_projection_planes(sd->cam_transform);
	for (int i = 0; i < 6; i++) {
		v.planes[i][0] = pl[i].normal.x;
		v.planes[i][1] = pl[i].normal.y;
		v.planes[i][2] = pl[i].normal.z;
		v.planes[i][3] = pl[i].d;
	}
	v.cull[0] = chunks.size();
	v.cull[1] = sd->camera_visible_layers;
	v.cull[2] = classes.size();
	v.cull[3] = p_rd->directional_light_count;
	RendererSceneRenderRD *sr = RendererSceneRenderRD::get_singleton();
	v.shadow_px[0] = sd->directional_shadow_pixel_size.x;
	v.shadow_px[1] = sd->directional_shadow_pixel_size.y;
	v.shadow_px[2] = MIN(32, sr->directional_soft_shadow_samples_get());
	v.shadow_px[3] = debug_colors ? 1.0 : 0.0;
	RendererRD::MaterialStorage::store_soft_shadow_kernel(sr->directional_soft_shadow_kernel_get(), &v.kernel[0][0]);
	const Size2i vs = p_rd->render_buffers.is_valid() ? p_rd->render_buffers->get_internal_size() : Size2i(1, 1);
	v.viewport[0] = vs.x;
	v.viewport[1] = vs.y;
	v.viewport[2] = Math::abs(sd->cam_projection.columns[1][1]) * vs.y * 0.5;
	const bool occ_now = occlusion && can_hiz;
	v.hiz[0] = (vsize.x + 7) / 8;
	v.hiz[1] = (vsize.y + 7) / 8;
	v.hiz[2] = occ_now ? 1.0 : 0.0;
	if (cone_cull < 0 || (Engine::get_singleton()->get_frames_drawn() & 63) == 0) {
		cone_cull = OS::get_singleton()->get_environment("FM3_STATIC_CONE") == "1" ? 1 : 0; // (off: it dropped ~1 % of the chunks, nothing measurable; read every 64 frames)
	}
	v.hiz[3] = cone_cull == 1 && !sd->cam_projection.is_orthogonal() ? 1.0 : 0.0;
	rd->buffer_update(s.view_ub, 0, sizeof(View), &v);
	if (occ_now) {
		_occluders(s);
	}
	people_now = people_ready && (sd->camera_visible_layers & people_layers) != 0;
	if (people_now) {
		_people_slot(s);
	}
	rd->buffer_clear(s.counts, 0, (classes.size() * BINS + 2) * 4);

	RD::ComputeListID cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, cull_pipeline);
	rd->compute_list_bind_uniform_set(cl, s.cull_set, 0);
	rd->compute_list_dispatch(cl, (chunks.size() + 63) / 64, 1, 1);
	if (merge_bins < 0 || (Engine::get_singleton()->get_frames_drawn() & 63) == 0) {
		merge_bins = OS::get_singleton()->get_environment("FM3_STATIC_MERGE") == "1" ? 1 : 0; // (read every 64 frames: same-boot A/B)
	}
	if (merge_bins == 1 && max_room > 0) {
		rd->compute_list_add_barrier(cl);
		rd->compute_list_bind_compute_pipeline(cl, compact_pipeline);
		rd->compute_list_bind_uniform_set(cl, s.compact_set, 0);
		rd->compute_list_dispatch(cl, (max_room * BINS + 63) / 64, classes.size(), 1);
	}
	rd->compute_list_end();
	cur_slot = si;
}

void FM3Static::_draw(int64_t p_list, RID p_fb, bool p_reverse_cull) {
	if (cur_slot < 0) {
		return;
	}
	const Slot &s = slots[cur_slot];
	cur_slot = -1;
	if (draw_order < 0 || (Engine::get_singleton()->get_frames_drawn() & 63) == 0) {
		draw_order = OS::get_singleton()->get_environment("FM3_STATIC_ORDER") == "0" ? 0 : 1; // (read again every 64 frames: same-boot A/B)
		cut_pre = OS::get_singleton()->get_environment("FM3_STATIC_CUTPRE") == "1" ? 1 : 0;
		const String sk = OS::get_singleton()->get_environment("FM3_STATIC_SKIPCLASS");
		skip_class = sk.is_empty() ? -1 : sk.to_int();
		skip_mask = 0;
		for (const String &part : sk.split("+", false)) {
			const int k = part.to_int();
			if (k >= 0 && k < 64) {
				skip_mask |= uint64_t(1) << k;
			}
		}
	}
	RD *rd = RD::get_singleton();
	const RD::FramebufferFormatID fmt = rd->framebuffer_get_format(p_fb);
	// solid near to far, the cut-outs near to far, the sky, the blended in their order (the cut-outs: their coverage is known only after shading: what stands before them
	// should be in the depth buffer by then)
	if (people_now) {
		_people_draw(p_list, fmt, s);
	}
	for (int pass = prepass ? 1 : 0; pass <= (prepass ? 2 : 0); pass++) {
		for (int group = 0; group < (pass == 1 ? 1 : 4); group++) {
			const bool merged = merge_bins == 1 && max_room > 0 && group != 3;
			const uint32_t nb = (group == 3 || merged) ? 1 : BINS;
			const uint32_t nc = classes.size();
			// (the cut-outs with their own depth first: sub 0 their depth, sub 1 everything of the group, them at equal depth)
			const bool cpre = group == 1 && pass == 0 && cut_pre == 1;
			for (int sub = cpre ? 0 : 1; sub <= 1; sub++) {
			RID bound;
			for (uint32_t k = 0; k < nb * nc; k++) {
				// (draw_order 1: class by class, its bins near to far after one pipeline bind; 0: bin by bin over all classes)
				const uint32_t bin = draw_order == 1 ? k % nb : k / nc;
				const uint32_t c = draw_order == 1 ? k / nb : k % nc;
				if ((c < 64 && (skip_mask >> c) & 1) || (classes[c].cut == 0 ? 0 : (classes[c].cut == 4 ? 2 : (classes[c].cut == 3 ? 3 : 1))) != group) {
					continue;
				}
				const bool own_depth = cpre && classes[c].cut == 2 && classes[c].mode == 0;
				if (sub == 0 && !own_depth) {
					continue;
				}
				{
					const RID p = _pipeline(c, fmt, p_reverse_cull, own_depth ? (sub == 0 ? 3 : 4) : pass);
					if (p.is_null()) {
						continue;
					}
					if (p != bound) {
						rd->draw_list_bind_render_pipeline(p_list, p);
						rd->draw_list_bind_uniform_set(p_list, pass == 1 ? s.depth_set : s.draw_set, 0);
						if (pass != 1) {
							rd->draw_list_bind_uniform_set(p_list, tex_set, 1);
						}
						rd->draw_list_bind_vertex_array(p_list, varray);
						rd->draw_list_bind_index_array(p_list, iarray);
						bound = p;
					}
					if (group == 3) {
						rd->draw_list_draw_indirect(p_list, true, s.commands, classes[c].first_chunk * BINS * COMMAND_SIZE, classes[c].chunk_count, COMMAND_SIZE);
						continue;
					}
					if (merged) {
						rd->draw_list_draw_indexed_indirect_count(p_list, s.merged, classes[c].first_chunk * BINS * COMMAND_SIZE, s.totals, c * 4, classes[c].chunk_count * BINS, COMMAND_SIZE);
						continue;
					}
					rd->draw_list_draw_indexed_indirect_count(p_list, s.commands, (classes[c].first_chunk * BINS + bin * classes[c].chunk_count) * COMMAND_SIZE,
							s.counts, (c * BINS + bin) * 4, classes[c].chunk_count, COMMAND_SIZE);
				}
			}
			}
		}
	}
}

// ---- the crowd ----

struct PVert {
	float p[3];
	int16_t n[4];
	float uv[2], b[2];
};
static_assert(sizeof(PVert) == 36);

void FM3Static::people_clear() {
	RD *rd = RD::get_singleton();
	people_ready = false;
	pmodels.clear();
	persons.clear();
	ptex.clear();
	panim_tex = Ref<Texture2D>();
	ppipelines.clear();
	if (!rd) {
		return;
	}
	for (Slot &s : slots) {
		for (RID *r : { &s.people_cmd, &s.people_vis }) {
			if (r->is_valid()) {
				rd->free_rid(*r);
				*r = RID();
			}
		}
		s.people_cull_set = RID();
		s.people_draw_set = RID();
	}
	for (RID *r : { &pdraw_shader, &pcull_shader, &piarray, &pibuf, &pvarray, &pvbuf, &pperson_buf, &pblock_ub, &pcmd_template }) {
		if (r->is_valid()) {
			rd->free_rid(*r);
			*r = RID();
		}
	}
	ptex_set = RID();
	pcull_pipeline = RID();
}

int FM3Static::people_add_model(const Ref<Mesh> &p_full, const Ref<Mesh> &p_mid, const Ref<Mesh> &p_low) {
	ERR_FAIL_COND_V(p_full.is_null(), -1);
	PModel m;
	m.mesh[0] = p_full;
	m.mesh[1] = p_mid.is_valid() ? p_mid : p_full;
	for (int l = 2; l < PEOPLE_LODS; l++) {
		m.mesh[l] = p_low.is_valid() ? p_low : m.mesh[1];
	}
	pmodels.push_back(m);
	return pmodels.size() - 1;
}

int FM3Static::people_add_levels(const Array &p_meshes) {
	PModel m;
	Ref<Mesh> last;
	for (int l = 0; l < PEOPLE_LODS; l++) {
		const Ref<Mesh> q = l < p_meshes.size() ? Ref<Mesh>(p_meshes[l]) : Ref<Mesh>();
		last = q.is_valid() ? q : last;
		ERR_FAIL_COND_V(last.is_null(), -1);
		m.mesh[l] = last;
	}
	pmodels.push_back(m);
	return pmodels.size() - 1;
}

int FM3Static::people_add_texture(const Ref<Texture2D> &p_tex) {
	ptex.push_back(p_tex);
	return ptex.size() - 1;
}

bool FM3Static::_spirv(RD::ShaderStage p_stage, const String &p_dir, const PackedStringArray &p_files, const String &p_defs, Vector<RD::ShaderStageSPIRVData> &r_out) {
	String src = "#version 450\n#extension GL_EXT_nonuniform_qualifier : require\n#extension GL_EXT_samplerless_texture_functions : require\n#define BINS " + itos(BINS) + "\n" + p_defs;
	for (const String &f : p_files) {
		src += FileAccess::get_file_as_string(p_dir.path_join(f));
	}
	String err;
	RD::ShaderStageSPIRVData d;
	d.shader_stage = p_stage;
	d.spirv = RD::get_singleton()->shader_compile_spirv_from_source(p_stage, src, RD::SHADER_LANGUAGE_GLSL, &err);
	if (d.spirv.is_empty()) {
		last_error = p_files[p_files.size() - 1] + ": " + err;
		return false;
	}
	r_out.push_back(d);
	return true;
}

String FM3Static::people_build(const String &p_dir, const PackedFloat32Array &p_people, const Ref<Texture2D> &p_anim, int p_bones, int p_layers) {
	RD *rd = RD::get_singleton();
	ERR_FAIL_NULL_V(rd, "no RenderingDevice");
	if (pmodels.is_empty() || p_people.size() < 10 || ptex.is_empty()) {
		return "no people";
	}
	LocalVector<PVert> vb;
	LocalVector<uint32_t> ib;
	LocalVector<uint32_t> cmd; // (5 a command)
	const int n = p_people.size() / 10;
	persons.resize(n);
	const float *f = p_people.ptr();
	for (int i = 0; i < n; i++, f += 10) {
		Person &p = persons[i];
		for (int k = 0; k < 4; k++) {
			p.place[k] = f[k];
			p.anim[k] = f[4 + k];
		}
		p.model = CLAMP(int(f[8]), 0, int(pmodels.size()) - 1);
		p.tex = CLAMP(int(f[9]), 0, int(ptex.size()) - 1);
		p.phase = Math::fract(Math::sin(i * 12.9898) * 43758.5453) * 200.0;
		p.pad = 0;
		pmodels[p.model].count++;
	}
	uint32_t room = 0;
	for (const PModel &m : pmodels) {
		for (int l = 0; l < PEOPLE_LODS; l++) {
			const Array a = m.mesh[l]->surface_get_arrays(0);
			const PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
			const PackedVector3Array nr = a[Mesh::ARRAY_NORMAL];
			const PackedVector2Array u = a[Mesh::ARRAY_TEX_UV];
			const PackedVector2Array u2 = a[Mesh::ARRAY_TEX_UV2];
			const PackedInt32Array ix = a[Mesh::ARRAY_INDEX];
			const uint32_t v0 = vb.size(), i0 = ib.size();
			for (int i = 0; i < v.size(); i++) {
				PVert q = {};
				q.p[0] = v[i].x;
				q.p[1] = v[i].y;
				q.p[2] = v[i].z;
				if (nr.size() == v.size()) {
					q.n[0] = int16_t(CLAMP(nr[i].x, -1.0f, 1.0f) * 32767);
					q.n[1] = int16_t(CLAMP(nr[i].y, -1.0f, 1.0f) * 32767);
					q.n[2] = int16_t(CLAMP(nr[i].z, -1.0f, 1.0f) * 32767);
				}
				if (u.size() == v.size()) {
					q.uv[0] = u[i].x;
					q.uv[1] = u[i].y;
				}
				if (u2.size() == v.size()) {
					q.b[0] = u2[i].x;
					q.b[1] = u2[i].y;
				}
				vb.push_back(q);
			}
			for (int i = 0; i < ix.size(); i++) {
				ib.push_back(v0 + ix[i]);
			}
			cmd.push_back(ib.size() - i0);
			cmd.push_back(0);
			cmd.push_back(i0);
			cmd.push_back(0);
			cmd.push_back(room);
			room += m.count;
		}
	}
	pcmd_count = cmd.size() / 5;
	pvbuf = rd->vertex_buffer_create(vb.size() * sizeof(PVert), bytes_of(vb));
	pibuf = rd->index_buffer_create(ib.size(), RD::INDEX_BUFFER_FORMAT_UINT32, bytes_of(ib));
	piarray = rd->index_array_create(pibuf, 0, ib.size());
	Vector<RD::VertexAttribute> va;
	const RD::DataFormat fm[4] = { RD::DATA_FORMAT_R32G32B32_SFLOAT, RD::DATA_FORMAT_R16G16B16A16_SNORM, RD::DATA_FORMAT_R32G32_SFLOAT, RD::DATA_FORMAT_R32G32_SFLOAT };
	const uint32_t of[4] = { 0, 12, 20, 28 };
	Vector<RID> src;
	for (int i = 0; i < 4; i++) {
		RD::VertexAttribute d;
		d.location = i;
		d.offset = of[i];
		d.format = fm[i];
		d.stride = sizeof(PVert);
		va.push_back(d);
		src.push_back(pvbuf);
	}
	pvformat = rd->vertex_format_create(va);
	pvarray = rd->vertex_array_create(vb.size(), pvformat, src);
	pperson_buf = rd->storage_buffer_create(persons.size() * sizeof(Person), bytes_of(persons));
	pcmd_template = rd->storage_buffer_create(cmd.size() * 4, bytes_of(cmd));
	pblock_ub = rd->uniform_buffer_create(sizeof(PeopleBlock));
	// (k[0], lod[2]: people_set_far; the bones are in each person's record)
	pblock.k[1] = p_anim.is_valid() ? p_anim->get_width() : 1;
	pblock.k[2] = n;
	pblock.k[3] = pmodels.size();
	panim_tex = p_anim;
	people_layers = p_layers;

	const String defs = "#define PEOPLE_TEX " + itos(ptex.size()) + "\n#define PEOPLE_LODS " + itos(PEOPLE_LODS) + "u\n";
	Vector<RD::ShaderStageSPIRVData> cs, ds;
	if (!_spirv(RD::SHADER_STAGE_COMPUTE, p_dir, { "common.glsl", "people_common.glsl", "occlusion.glsl", "people_cull.glsl" }, defs, cs) ||
			!_spirv(RD::SHADER_STAGE_VERTEX, p_dir, { "common.glsl", "people_common.glsl", "people_vert.glsl" }, defs, ds) ||
			!_spirv(RD::SHADER_STAGE_FRAGMENT, p_dir, { "common.glsl", "people_common.glsl", "people_frag.glsl" }, defs, ds)) {
		const String e = last_error;
		people_clear();
		return e;
	}
	pcull_shader = rd->shader_create_from_spirv(cs, "fm3_people_cull");
	pcull_pipeline = rd->compute_pipeline_create(pcull_shader);
	pdraw_shader = rd->shader_create_from_spirv(ds, "fm3_people_draw");
	RendererRD::TextureStorage *ts = RendererRD::TextureStorage::get_singleton();
	const RID white = ts->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_WHITE);
	RD::Uniform u;
	u.uniform_type = RD::UNIFORM_TYPE_TEXTURE;
	u.binding = 0;
	for (const Ref<Texture2D> &t : ptex) {
		const RID r = t.is_valid() ? ts->texture_get_rd_texture(t->get_rid()) : RID();
		u.append_id(r.is_valid() ? r : white);
	}
	Vector<RD::Uniform> us;
	us.push_back(u);
	ptex_set = rd->uniform_set_create(us, pdraw_shader, 1);
	panim = panim_tex.is_valid() ? ts->texture_get_rd_texture(panim_tex->get_rid()) : white;
	if (pcull_pipeline.is_null() || ptex_set.is_null()) {
		people_clear();
		return "the crowd's shaders were refused";
	}
	people_ready = true;
	return "";
}

void FM3Static::people_set(const Vector3 &p_dark, const Vector3 &p_light, double p_cheer_r, double p_px_full, double p_px_mid, bool p_mid_only) {
	put3(pblock.dark, p_dark, pblock.dark[3]);
	put3(pblock.light, p_light, p_cheer_r);
	pblock.lod[0] = p_px_full;
	pblock.lod[1] = p_px_mid;
	pblock.lod[3] = p_mid_only ? 1.0 : 0.0;
}

void FM3Static::people_set_far(double p_px_low, double p_px_tiny) {
	pblock.lod[2] = p_px_low;
	pblock.k[0] = p_px_tiny;
}

void FM3Static::people_time(double p_frame) {
	MutexLock lock(upload_mutex);
	pblock.dark[3] = Math::fmod(p_frame, 100000.0);
	upload_people = people_ready;
}

void FM3Static::_flush_uploads() {
	MutexLock lock(upload_mutex);
	RD *rd = RD::get_singleton();
	if (upload_people && pblock_ub.is_valid()) {
		rd->buffer_update(pblock_ub, 0, sizeof(PeopleBlock), &pblock);
	}
	if (upload_hidden && hidden_buf.is_valid() && hidden.size()) {
		rd->buffer_update(hidden_buf, 0, hidden.size() * 4, hidden.ptr());
	}
	if (upload_mats && mat_buf.is_valid() && mats.size()) {
		rd->buffer_update(mat_buf, 0, mats.size() * sizeof(Mat), mats.ptr());
	}
	upload_people = upload_hidden = upload_mats = false;
}

// (after the view's uniform buffer is written: the people this view sees)
void FM3Static::_people_slot(Slot &s) {
	RD *rd = RD::get_singleton();
	if (s.people_cmd.is_null()) {
		s.people_cmd = rd->storage_buffer_create(pcmd_count * COMMAND_SIZE, Span<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
		s.people_vis = rd->storage_buffer_create(persons.size() * PEOPLE_LODS * 4);
		s.people_cull_set = RID();
		s.people_draw_set = RID();
	}
	if (s.people_cull_set.is_null()) {
		Vector<RD::Uniform> cs;
		cs.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub));
		cs.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, pperson_buf));
		cs.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 2, pblock_ub));
		cs.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, s.people_cmd));
		cs.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, s.people_vis));
		cs.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 8, s.hiz0.is_valid() ? s.hiz0 : hiz_none));
		cs.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 9, s.hiz1.is_valid() ? s.hiz1 : hiz_none));
		s.people_cull_set = rd->uniform_set_create(cs, pcull_shader, 0);
	}
	if (s.people_draw_set.is_null()) {
		Vector<RD::Uniform> ds;
		ds.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, s.view_ub));
		ds.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, pperson_buf));
		ds.push_back(uni(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 2, pblock_ub));
		ds.push_back(uni(RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, s.people_vis));
		ds.push_back(uni(RD::UNIFORM_TYPE_TEXTURE, 5, panim));
		ds.push_back(uni(RD::UNIFORM_TYPE_SAMPLER, 6, sampler));
		s.people_draw_set = rd->uniform_set_create(ds, pdraw_shader, 0);
	}
	rd->buffer_copy(pcmd_template, s.people_cmd, 0, 0, pcmd_count * COMMAND_SIZE);
	RD::ComputeListID cl = rd->compute_list_begin();
	rd->compute_list_bind_compute_pipeline(cl, pcull_pipeline);
	rd->compute_list_bind_uniform_set(cl, s.people_cull_set, 0);
	rd->compute_list_dispatch(cl, (persons.size() + 63) / 64, 1, 1);
	rd->compute_list_end();
}

void FM3Static::_people_draw(int64_t p_list, RD::FramebufferFormatID p_fmt, const Slot &s) {
	RD *rd = RD::get_singleton();
	RID *pf = ppipelines.getptr(p_fmt);
	if (!pf) {
		RD::PipelineRasterizationState rs;
		rs.cull_mode = RD::POLYGON_CULL_DISABLED;
		RD::PipelineMultisampleState ms;
		ms.sample_count = rd->framebuffer_format_get_texture_samples(p_fmt, 0);
		RD::PipelineDepthStencilState dss;
		dss.enable_depth_test = true;
		dss.enable_depth_write = true;
		dss.depth_compare_operator = RD::COMPARE_OP_GREATER_OR_EQUAL;
		ppipelines[p_fmt] = rd->render_pipeline_create(pdraw_shader, p_fmt, pvformat, RD::RENDER_PRIMITIVE_TRIANGLES, rs, ms, dss,
				RD::PipelineColorBlendState::create_disabled(3));
		pf = ppipelines.getptr(p_fmt);
	}
	if (pf->is_null()) {
		return;
	}
	rd->draw_list_bind_render_pipeline(p_list, *pf);
	rd->draw_list_bind_uniform_set(p_list, s.people_draw_set, 0);
	rd->draw_list_bind_uniform_set(p_list, ptex_set, 1);
	rd->draw_list_bind_vertex_array(p_list, pvarray);
	rd->draw_list_bind_index_array(p_list, piarray);
	rd->draw_list_draw_indirect(p_list, true, s.people_cmd, 0, pcmd_count, COMMAND_SIZE);
}

void FM3Static::set_enabled(bool p_on) {
	enabled = p_on && ready;
	if (enabled) {
		active = this;
		RendererSceneRenderImplementation::fm3_static_hooks.cull = _hook_cull;
		RendererSceneRenderImplementation::fm3_static_hooks.draw = _hook_draw;
	} else if (active == this) {
		active = nullptr;
		RendererSceneRenderImplementation::fm3_static_hooks.cull = nullptr;
		RendererSceneRenderImplementation::fm3_static_hooks.draw = nullptr;
	}
}

void FM3Static::set_ranges(const PackedFloat32Array &p_ranges) {
	ERR_FAIL_COND(ready);
	ranges_in = p_ranges;
}

void FM3Static::set_hidden(const PackedByteArray &p_hidden) {
	if (!ready) {
		return;
	}
	MutexLock lock(upload_mutex);
	memset(hidden.ptr(), 0, hidden.size() * 4);
	const int n = MIN((int)p_hidden.size(), (int)node_total);
	for (int i = 0; i < n; i++) {
		if (p_hidden[i]) {
			hidden[i >> 5] |= 1u << (i & 31);
		}
	}
	upload_hidden = true;
}

void FM3Static::set_globals(const Dictionary &p_g) {
	auto g = [&](const char *k, const Variant &d) {
		const Variant v = p_g.get(k, d);
		return v.get_type() == Variant::NIL ? d : v;
	};
	put3(globals.ambient, g("ambient", Vector3(0.14, 0.14, 0.18)), 1.0);
	put3(globals.sun, g("sun", Vector3(1.58, 1.57, 1.5)), float(g("shadow_strength", 0.85)));
	put3(globals.shadow_tint, g("shadow_tint", Vector3(-1, -1, -1)), float(g("sky_dy", 0.0)));
	put4(globals.road_spec, g("road_spec", Vector4(0.4, 0.7, -2.0, -0.5)));
	put4(globals.road_gloss, g("road_gloss", Vector4(10.0, 20.0, 0.5, 0.75)));
	put3(globals.sun_dir, g("sun_dir", Vector3(0, 1, 0)), bool(g("road_spec_on", false)) ? 1.0 : 0.0);
	put3(globals.env_zenith, g("env_zenith", Vector3(0.40, 0.58, 0.74)), bool(g("road_gate_clamp", true)) ? 1.0 : 0.0);
	put3(globals.env_horizon, g("env_horizon", Vector3(0.45, 0.52, 0.56)), bool(g("road_skid_sat", true)) ? 1.0 : 0.0);
	put3(globals.env_ground, g("env_ground", Vector3(0.16, 0.16, 0.14)), bool(g("grain_lum", true)) ? 1.0 : 0.0);
	globals.bias[3] = float(g("alpha_mip_k", 0.25));
	globals.misc[0] = float(g("paint_gain", 1.1));
	globals.misc[1] = float(g("road1_gain", 1.0));
	globals.misc[2] = float(g("unlit_level", 0.6));
	globals.misc[3] = float(g("out_max", 1.0));
	const Vector2 rf = g("relief_flip", Vector2(1, 1));
	globals.misc2[0] = rf.x;
	globals.misc2[1] = rf.y;
	globals.misc2[2] = float(g("tree_cut", 0.25));
	globals.misc2[3] = float(g("tree_fade_max", 20.0));
	debug_colors = bool(g("debug_colors", false));
}

void FM3Static::set_cars(const PackedVector2Array &p_cars, double p_full, double p_zero) {
	const int n = MIN((int)p_cars.size(), 32);
	for (int i = 0; i < n; i++) {
		globals.cars[i >> 1][(i & 1) * 2] = p_cars[i].x;
		globals.cars[i >> 1][(i & 1) * 2 + 1] = p_cars[i].y;
	}
	globals.car_k[0] = n;
	globals.car_k[1] = p_full;
	globals.car_k[2] = p_zero;
	globals.car_k[3] = p_full > 0.0 ? 1.0 : 0.0;
}

void FM3Static::set_fog(const Color &p_color, const Vector4 &p_k) {
	put4(globals.fog_color, p_color);
	put4(globals.fog_k, p_k);
}

void FM3Static::sync_materials() {
	if (!ready) {
		return;
	}
	const uint32_t tn = textures.size();
	for (uint32_t i = 0; i < mats.size(); i++) {
		_fill_material(i);
	}
	if (textures.size() != tn) {
		// (a texture the table has not: the table is fixed at build)
		for (Mat &m : mats) {
			for (int k = 0; k < 4; k++) {
				m.tex[k] = m.tex[k] > tn ? 0 : m.tex[k];
			}
			m.tex_b[0] = m.tex_b[0] > tn ? 0 : m.tex_b[0];
			m.tex_b[1] = m.tex_b[1] > tn ? 0 : m.tex_b[1];
		}
		for (uint32_t i = tn; i < textures.size(); i++) {
			tex_index.erase(textures[i]->get_rid());
		}
		textures.resize(tn);
	}
	MutexLock lock(upload_mutex);
	upload_mats = true;
}

Dictionary FM3Static::stats() {
	Dictionary d;
	d["nodes"] = node_total;
	d["materials"] = mats.size();
	d["textures"] = textures.size() + 1;
	d["vertices"] = vertex_total;
	d["triangles"] = index_total / 3;
	d["chunks"] = chunks.size();
	d["classes"] = classes.size();
	d["views"] = slots.size();
	d["people"] = persons.size();
	Array occ;
	Array vis; // (tests: the visible chunks per view, all classes; reads back from the GPU)
	for (const Slot &s : slots) {
		const Vector<uint8_t> b = RD::get_singleton()->buffer_get_data(s.counts);
		uint32_t n = 0;
		for (uint32_t i = 0; i < classes.size() * BINS; i++) {
			n += ((const uint32_t *)b.ptr())[i];
		}
		vis.push_back(n);
		occ.push_back(((const uint32_t *)b.ptr())[classes.size() * BINS]);
	}
	d["occluded_chunks"] = occ;
	Array conec;
	for (const Slot &s : slots) {
		const Vector<uint8_t> b = RD::get_singleton()->buffer_get_data(s.counts);
		conec.push_back(((const uint32_t *)b.ptr())[classes.size() * BINS + 1]);
	}
	d["cone_culled"] = conec;
	Array ci; // (tests: each class's mode, cut, two-sided, chunks, triangles, and its visible chunks per view)
	for (uint32_t c = 0; c < classes.size(); c++) {
		uint64_t tris = 0;
		for (uint32_t k = 0; k < classes[c].chunk_count; k++) {
			tris += chunks[classes[c].first_chunk + k].index_count / 3;
		}
		Array e;
		e.push_back(classes[c].mode);
		e.push_back(classes[c].cut);
		e.push_back(classes[c].two_sided);
		e.push_back(classes[c].chunk_count);
		e.push_back(tris);
		for (const Slot &s : slots) {
			const Vector<uint8_t> b = RD::get_singleton()->buffer_get_data(s.counts);
			uint32_t n = 0;
			for (uint32_t i = 0; i < BINS; i++) {
				n += ((const uint32_t *)b.ptr())[c * BINS + i];
			}
			e.push_back(n);
		}
		ci.push_back(e);
	}
	d["class_info"] = ci;
	d["cone_chunks"] = cone_chunks;
	d["cone_agree"] = cone_agree;
	if (people_ready) { // (tests: the people each view drew per level of detail, and their triangles)
		Array pl, pt;
		for (const Slot &s : slots) {
			if (s.people_cmd.is_null()) {
				continue;
			}
			const Vector<uint8_t> b = RD::get_singleton()->buffer_get_data(s.people_cmd);
			const uint32_t *c = (const uint32_t *)b.ptr();
			PackedInt32Array lv, tr;
			lv.resize(PEOPLE_LODS);
			tr.resize(PEOPLE_LODS);
			lv.fill(0);
			tr.fill(0);
			for (uint32_t i = 0; i < pcmd_count; i++) {
				lv.write[i % PEOPLE_LODS] += c[i * 5 + 1];
				tr.write[i % PEOPLE_LODS] += c[i * 5 + 1] * (c[i * 5] / 3);
			}
			pl.push_back(lv);
			pt.push_back(tr);
		}
		d["people_levels"] = pl;
		d["people_triangles"] = pt;
	}
	d["occluder_triangles"] = occ_tris;
	d["doubles"] = doubles;
	d["visible_chunks"] = vis;
	d["mb"] = (vertex_total * 56.0 + index_total * 4.0) / 1048576.0;
	return d;
}

void FM3Static::_free_gpu() {
	people_clear();
	RD *rd = RD::get_singleton();
	if (!rd) {
		return;
	}
	auto fr = [&](RID &r) {
		if (r.is_valid()) {
			rd->free_rid(r);
			r = RID();
		}
	};
	for (Slot &s : slots) { // (the uniform sets go with their buffers, the pipelines with their shader)
		_slot_free(s);
	}
	slots.clear();
	pipelines.clear();
	fr(hiz_shader0);
	fr(hiz_shader1);
	fr(hiz_none);
	occ_pipelines.clear();
	fr(occ_shader);
	fr(occ_cull_shader);
	fr(occ_iarray);
	fr(occ_ibuf);
	fr(occ_varray);
	fr(occ_chunk_buf);
	fr(draw_shader);
	fr(mask_shader);
	fr(depth_shader);
	fr(cull_shader);
	fr(compact_shader);
	fr(class_tab);
	fr(iarray);
	fr(ibuf);
	fr(varray);
	fr(vbuf_pos);
	fr(vbuf_attr);
	fr(chunk_buf);
	fr(mat_buf);
	fr(hidden_buf);
	fr(range_buf);
	fr(sampler);
	fr(shadow_sampler);
	tex_set = RID();
	cull_pipeline = RID();
	compact_pipeline = RID();
}

void FM3Static::clear() {
	set_enabled(false);
	_free_gpu();
	items.clear();
	classes.clear();
	chunks.clear();
	mats.clear();
	mat_src.clear();
	textures.clear();
	tex_index.clear();
	hidden.clear();
	node_total = 0;
	ready = false;
}

FM3Static::~FM3Static() {
	clear();
}

void FM3Static::_bind_methods() {
	ClassDB::bind_method(D_METHOD("add", "mesh", "xform", "material", "mode", "two_sided", "car_shadow", "layers", "cut"), &FM3Static::add);
	ClassDB::bind_method(D_METHOD("build", "shader_dir", "chunk_triangles"), &FM3Static::build);
	ClassDB::bind_method(D_METHOD("set_enabled", "on"), &FM3Static::set_enabled);
	ClassDB::bind_method(D_METHOD("get_enabled"), &FM3Static::get_enabled);
	ClassDB::bind_method(D_METHOD("set_prepass", "on"), &FM3Static::set_prepass);
	ClassDB::bind_method(D_METHOD("set_occlusion", "on"), &FM3Static::set_occlusion);
	ClassDB::bind_method(D_METHOD("get_occlusion"), &FM3Static::get_occlusion);
	ClassDB::bind_method(D_METHOD("get_prepass"), &FM3Static::get_prepass);
	ClassDB::bind_method(D_METHOD("set_hidden", "hidden"), &FM3Static::set_hidden);
	ClassDB::bind_method(D_METHOD("set_ranges", "ranges"), &FM3Static::set_ranges);
	ClassDB::bind_method(D_METHOD("set_globals", "globals"), &FM3Static::set_globals);
	ClassDB::bind_method(D_METHOD("set_cars", "cars", "full", "zero"), &FM3Static::set_cars);
	ClassDB::bind_method(D_METHOD("set_fog", "color", "k"), &FM3Static::set_fog);
	ClassDB::bind_method(D_METHOD("sync_materials"), &FM3Static::sync_materials);
	ClassDB::bind_method(D_METHOD("people_clear"), &FM3Static::people_clear);
	ClassDB::bind_method(D_METHOD("people_add_model", "full", "mid", "low"), &FM3Static::people_add_model);
	ClassDB::bind_method(D_METHOD("people_add_levels", "meshes"), &FM3Static::people_add_levels);
	ClassDB::bind_method(D_METHOD("people_set_far", "px_low", "px_tiny"), &FM3Static::people_set_far);
	ClassDB::bind_method(D_METHOD("people_add_texture", "texture"), &FM3Static::people_add_texture);
	ClassDB::bind_method(D_METHOD("people_build", "shader_dir", "people", "anim", "bones", "layers"), &FM3Static::people_build);
	ClassDB::bind_method(D_METHOD("people_set", "dark", "light", "cheer_r", "px_full", "px_mid", "mid_only"), &FM3Static::people_set);
	ClassDB::bind_method(D_METHOD("people_time", "frame"), &FM3Static::people_time);
	ClassDB::bind_method(D_METHOD("stats"), &FM3Static::stats);
	ClassDB::bind_method(D_METHOD("clear"), &FM3Static::clear);
}
