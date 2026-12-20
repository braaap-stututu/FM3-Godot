// FM3Live: see fm3_live.h.
#include "fm3_live.h"

#include "core/math/math_funcs.h"
#include "core/object/class_db.h"
#include "core/os/os.h"
#include "core/templates/hash_map.h"
#include "scene/3d/mesh_instance_3d.h"
#include "scene/3d/node_3d.h"
#include "scene/3d/visual_instance_3d.h"
#include "servers/rendering/rendering_server.h"

void FM3Live::_bind_methods() {
	ClassDB::bind_method(D_METHOD("profile_enable", "on"), &FM3Live::profile_enable);
	// (2026-12-17) present in builds whose sample() extrapolates past the newest frame (FM3_LIVE_EXTRAP): the viewer
	// samples in GDScript instead while an older build lacks it
	ClassDB::bind_method(D_METHOD("extrap_ms"), &FM3Live::extrap_ms);
	ClassDB::bind_method(D_METHOD("profile"), &FM3Live::profile);
	ClassDB::bind_method(D_METHOD("shade_set", "bin", "tiles", "tile"), &FM3Live::shade_set);
	ClassDB::bind_method(D_METHOD("shade_window", "x0", "z0", "n", "y"), &FM3Live::shade_window);
	ClassDB::bind_method(D_METHOD("set_parts", "nodes", "cars", "offsets", "wheel", "blur"), &FM3Live::set_parts);
	ClassDB::bind_method(D_METHOD("place", "moves", "wheel_moves", "speeds"), &FM3Live::place);
	ClassDB::bind_method(D_METHOD("set_parts_from", "car_parts"), &FM3Live::set_parts_from);
	ClassDB::bind_method(D_METHOD("be_floats", "raw"), &FM3Live::be_floats);
	ClassDB::bind_method(D_METHOD("damage_match", "sources", "verts"), &FM3Live::damage_match);
	ClassDB::bind_method(D_METHOD("damage_match_all", "sources", "part_sources", "verts"), &FM3Live::damage_match_all);
	ClassDB::bind_method(D_METHOD("spin_wheels", "moves", "wheel_moves", "car_inv", "wheel_inv", "hubs", "radius"), &FM3Live::spin_wheels);
	ClassDB::bind_method(D_METHOD("get_part_count"), &FM3Live::get_part_count);
	ClassDB::bind_method(D_METHOD("set_merged", "cars", "instances", "wheel"), &FM3Live::set_merged);
	ClassDB::bind_method(D_METHOD("place_merged", "moves", "wheel_moves"), &FM3Live::place_merged);
	ClassDB::bind_method(D_METHOD("bake_arrays", "items", "skin"), &FM3Live::bake_arrays);
	ClassDB::bind_method(D_METHOD("damage_deform", "orig", "vi", "cell", "fr", "dv", "tab", "lo", "hi", "any"), &FM3Live::damage_deform);
	ClassDB::bind_method(D_METHOD("sample", "frames", "t", "car_lead", "car_inv", "wheel_inv", "attached"), &FM3Live::sample);
	ClassDB::bind_method(D_METHOD("merge", "meshes", "xforms", "params"), &FM3Live::merge);
	ClassDB::bind_method(D_METHOD("set_direct", "direct"), &FM3Live::set_direct);
	ClassDB::bind_method(D_METHOD("get_direct"), &FM3Live::get_direct);
}

Ref<ArrayMesh> FM3Live::merge(const Array &p_meshes, const Array &p_xforms, const PackedFloat32Array &p_params) {
	ERR_FAIL_COND_V(p_meshes.size() != p_xforms.size() || p_params.size() != p_meshes.size() * 8, Ref<ArrayMesh>());
	PackedVector3Array verts, norms;
	PackedVector2Array uv1, uv2;
	PackedInt32Array idx;
	PackedFloat32Array c0, c1;
	for (int m = 0; m < p_meshes.size(); m++) {
		Ref<Mesh> mesh = p_meshes[m];
		if (mesh.is_null() || mesh->get_surface_count() < 1) {
			continue;
		}
		const Array a = mesh->surface_get_arrays(0);
		const PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
		const PackedVector3Array n = a[Mesh::ARRAY_NORMAL];
		const PackedVector2Array t1 = a[Mesh::ARRAY_TEX_UV];
		const PackedVector2Array t2 = a[Mesh::ARRAY_TEX_UV2];
		const PackedInt32Array ix = a[Mesh::ARRAY_INDEX];
		const int vc = v.size();
		if (vc == 0 || t1.size() != vc || t2.size() != vc) {
			continue;
		}
		const Transform3D xf = p_xforms[m];
		const Basis nb = xf.basis.inverse().transposed();
		const int base = verts.size();
		for (int i = 0; i < vc; i++) {
			verts.push_back(xf.xform(v[i]));
			norms.push_back(n.size() == vc ? nb.xform(n[i]).normalized() : Vector3(0, 1, 0));
			uv1.push_back(t1[i]);
			uv2.push_back(t2[i]);
			for (int k = 0; k < 4; k++) {
				c0.push_back(p_params[m * 8 + k]);
				c1.push_back(p_params[m * 8 + 4 + k]);
			}
		}
		if (ix.is_empty()) {
			for (int i = 0; i < vc; i++) {
				idx.push_back(base + i);
			}
		} else {
			for (int i = 0; i < ix.size(); i++) {
				idx.push_back(base + ix[i]);
			}
		}
	}
	Ref<ArrayMesh> out;
	out.instantiate();
	if (verts.is_empty()) {
		return out;
	}
	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = verts;
	arrays[Mesh::ARRAY_NORMAL] = norms;
	arrays[Mesh::ARRAY_TEX_UV] = uv1;
	arrays[Mesh::ARRAY_TEX_UV2] = uv2;
	// (CUSTOM0 / CUSTOM1 as half floats: 16 bytes a vertex instead of 48; the layers are integers below 2048, exact)
	auto halves = [](const PackedFloat32Array &p_f) {
		PackedByteArray b;
		b.resize(p_f.size() * 2);
		uint16_t *w = reinterpret_cast<uint16_t *>(b.ptrw());
		for (int i = 0; i < p_f.size(); i++) {
			w[i] = Math::make_half_float(p_f[i]);
		}
		return b;
	};
	arrays[Mesh::ARRAY_CUSTOM0] = halves(c0);
	arrays[Mesh::ARRAY_CUSTOM1] = halves(c1);
	arrays[Mesh::ARRAY_INDEX] = idx;
	// (FM3_MERGE_COMPRESS=1: Godot's compressed vertex attributes, as imported meshes have: positions 16-bit within the
	// mesh's box (a 64 m cell: ~1 mm), octahedral normals, half UVs)
	static const bool compress = OS::get_singleton()->get_environment("FM3_MERGE_COMPRESS") == "1";
	const uint64_t flags = (uint64_t(Mesh::ARRAY_CUSTOM_RGBA_HALF) << Mesh::ARRAY_FORMAT_CUSTOM0_SHIFT) |
			(uint64_t(Mesh::ARRAY_CUSTOM_RGBA_HALF) << Mesh::ARRAY_FORMAT_CUSTOM1_SHIFT) |
			(compress ? uint64_t(Mesh::ARRAY_FLAG_COMPRESS_ATTRIBUTES) : 0);
	out->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays, Array(), Dictionary(), flags);
	return out;
}

namespace {
// The frame index pair around time t and the blend (world_view.gd _sample's search).
void around(const Array &p_frames, double p_t, int &r_k0, int &r_k1, double &r_alpha) {
	const int n = p_frames.size();
	r_k1 = n - 1;
	r_k0 = r_k1;
	r_alpha = 1.0;
	if (Math::is_inf(p_t) || n <= 1) {
		return;
	}
	int i = n - 1;
	while (i > 0 && double(Dictionary(p_frames[i])["t"]) > p_t) {
		i--;
	}
	r_k0 = i;
	r_k1 = MIN(i + 1, n - 1);
	const double t0 = Dictionary(p_frames[r_k0])["t"];
	const double span = double(Dictionary(p_frames[r_k1])["t"]) - t0;
	r_alpha = span > 0.0 ? CLAMP((p_t - t0) / span, 0.0, 1.0) : 1.0;
	// (2026-12-17, world_view.gd _extrap) FM3_LIVE_EXTRAP=<ms>: past the newest frame, the last two frames' motion carried
	// on for at most that long instead of holding the newest frame
	static double extrap_ms = -1.0;
	if (extrap_ms < 0.0) {
		const String e = OS::get_singleton()->get_environment("FM3_LIVE_EXTRAP");
		extrap_ms = e.is_empty() ? 15.0 : e.to_float();  // (on by default, as world_view.gd)
	}
	const double tn = Dictionary(p_frames[n - 1])["t"];
	if (extrap_ms > 0.0 && p_t > tn) {
		const double tp = Dictionary(p_frames[n - 2])["t"];
		if (tn - tp > 0.0 && tn - tp <= 0.05) {
			r_k0 = n - 2;
			r_k1 = n - 1;
			r_alpha = MIN((p_t - tp) / (tn - tp), 1.0 + extrap_ms * 0.001 / (tn - tp));
		}
	}
}

// The value for key in frame k's dictionary `field`, or the latest earlier frame's (_car_in_frame / _wheels_in_frame).
const Variant *in_frame(const Array &p_frames, const StringName &p_field, const Variant &p_key, int p_k) {
	while (p_k >= 0) {
		const Dictionary d = Dictionary(p_frames[p_k])[p_field];
		const Variant *v = d.getptr(p_key);
		if (v) {
			return v;
		}
		p_k--;
	}
	return nullptr;
}

// A body between two steps (or past the last), as its move since the attach pose. (2026-12-20) Turned about its own origin: the
// moves blended as they are turn about the world's origin (the rotation along an arc, the place along a line), and a car
// hundreds of metres from it drifted 8 mm (p95), 14 mm at most, off its line in corners.
Transform3D move_at(const Transform3D &p_a0, const Transform3D &p_a1, const Transform3D &p_inv, double p_alpha) {
	const Basis b = (p_a0.basis * p_inv.basis).orthonormalized().slerp((p_a1.basis * p_inv.basis).orthonormalized(), p_alpha);
	return Transform3D(b, p_a0.origin.lerp(p_a1.origin, p_alpha) - b.xform(p_inv.affine_inverse().origin));
}
} // namespace

Dictionary FM3Live::sample(const Array &p_frames, double p_t, double p_car_lead, const Dictionary &p_car_inv, const Dictionary &p_wheel_inv,
		bool p_attached) {
	Dictionary out;
	if (p_frames.is_empty()) {
		return out;
	}
	int k0, k1;
	double alpha;
	around(p_frames, p_t, k0, k1, alpha);
	int kc0 = k0, kc1 = k1;
	double alphac = alpha;
	if (!Math::is_inf(p_t) && p_car_lead != 0.0 && p_frames.size() > 1) {
		around(p_frames, p_t + p_car_lead, kc0, kc1, alphac);
	}
	static const StringName s_cars = "cars", s_wheels = "wheels", s_cam = "cam", s_fov = "fov";
	Dictionary moves;
	Dictionary wmoves;
	if (p_attached) {
		for (const KeyValue<Variant, Variant> &kv : p_car_inv) {
			const Variant *a0 = in_frame(p_frames, s_cars, kv.key, kc0);
			const Variant *a1 = in_frame(p_frames, s_cars, kv.key, kc1);
			if (!a0 || !a1) {
				continue;
			}
			moves[kv.key] = move_at(Transform3D(*a0), Transform3D(*a1), Transform3D(kv.value), alphac);
		}
		for (const KeyValue<Variant, Variant> &kv : p_wheel_inv) {
			const Variant *w0v = in_frame(p_frames, s_wheels, kv.key, kc0);
			const Variant *w1v = in_frame(p_frames, s_wheels, kv.key, kc1);
			if (!w0v || !w1v) {
				continue;
			}
			const Array w0 = *w0v, w1 = *w1v, inv = kv.value;
			Array ws;
			for (int k = 0; k < 4; k++) {
				ws.push_back(move_at(Transform3D(w0[k]), Transform3D(w1[k]), Transform3D(inv[k]), alphac));
			}
			wmoves[kv.key] = ws;
		}
	}
	const Dictionary f0 = p_frames[k0], f1 = p_frames[k1];
	out[s_cam] = Transform3D(f0[s_cam]).interpolate_with(Transform3D(f1[s_cam]), alpha);
	out[s_fov] = Math::lerp(double(f0[s_fov]), double(f1[s_fov]), alpha);
	out["moves"] = moves;
	out["wmoves"] = wmoves;
	return out;
}

void FM3Live::set_parts(const Array &p_nodes, const PackedInt64Array &p_cars, const Array &p_offsets, const PackedInt32Array &p_wk,
		const PackedInt32Array &p_blur) {
	parts.clear();
	const int n = p_nodes.size();
	ERR_FAIL_COND(p_cars.size() != n || p_offsets.size() != n || p_wk.size() != n || p_blur.size() != n);
	parts.reserve(n);
	for (int i = 0; i < n; i++) {
		Object *o = p_nodes[i];
		if (!o) {
			continue;
		}
		Part p;
		p.node = o->get_instance_id();
		p.car = p_cars[i];
		p.offset = p_offsets[i];
		p.wk = p_wk[i];
		p.blur = p_blur[i];
		VisualInstance3D *vi = Object::cast_to<VisualInstance3D>(o);
		p.direct = vi && vi->get_child_count() == 0 && !String(vi->get_name()).contains("mirror");
		parts.push_back(p);
	}
}

// Each visible part: its wheel's move x offset (a wheel part with its car's wheel moves), else its car's move x offset;
// the blur kinds 0 / 1 faded by the car's speed (smoothstep 4..14 m/s), set only when it changes. Returns the parts
// placed. (The order and arithmetic of world_view.gd's GDScript loop, so the picture is the same.)
int FM3Live::place(const Dictionary &p_moves, const Dictionary &p_wmoves, const Dictionary &p_speeds) {
	int placed = 0;
	int64_t last_car = INT64_MIN;
	const Variant *move = nullptr;
	const Variant *wmove = nullptr;
	float blur = 0.0f;
	// (2026-12-07) A wheel part faded out completely (the sharp rims at speed, the blurred ones standing still) is left out
	// of the rendering server: at transparency 1 it was still drawn, in the transparent pass, for every car and view.
	// FM3_FADE_HIDE=0: drawn as before (read every 64 calls: a same-boot A/B flips it).
	static int fade_calls = 0;
	static bool fade_hide = true;
	if ((fade_calls++ & 63) == 0) {
		fade_hide = OS::get_singleton()->get_environment("FM3_FADE_HIDE") != "0";
	}
	RenderingServer *rs = RenderingServer::get_singleton();
	for (Part &p : parts) {
		Node3D *n = Object::cast_to<Node3D>(ObjectDB::get_instance(p.node));
		if (!n || !n->is_visible()) {
			continue;
		}
		if (p.car != last_car) {
			last_car = p.car;
			const Variant key = p.car;
			move = p_moves.getptr(key);
			wmove = p_wmoves.getptr(key);
			const Variant *sp = p_speeds.getptr(key);
			blur = Math::smoothstep(4.0f, 14.0f, sp ? float(*sp) : 0.0f);
		}
		if (p.blur == 0 || p.blur == 1) {
			GeometryInstance3D *gi = Object::cast_to<GeometryInstance3D>(n);
			if (gi) {
				const float tr = p.blur == 1 ? 1.0f - blur : blur;
				if (Math::abs(gi->get_transparency() - tr) > 0.0f) {
					gi->set_transparency(tr);
				}
				if (gi->is_inside_tree()) {
					// faded out: no colour pass but its shadow kept (the shadow pass ignores transparency, so the picture stays
					// the same), or hidden if it casts none; applied when the state changes (a parent's visibility change, which
					// resets the server's visibility, is a change too)
					const bool faded = fade_hide && tr >= 0.999f;
					const bool vis = gi->is_visible_in_tree();
					const GeometryInstance3D::ShadowCastingSetting own = gi->get_cast_shadows_setting();
					const int8_t st = int8_t((faded ? 1 : 0) | (vis ? 2 : 0) | (int(own) << 2));
					if (st != p.fade_state) {
						p.fade_state = st;
						const RID inst = gi->get_instance();
						if (faded && own == GeometryInstance3D::SHADOW_CASTING_SETTING_OFF) {
							rs->instance_set_visible(inst, false);
						} else {
							rs->instance_set_visible(inst, vis);
							rs->instance_geometry_set_cast_shadows_setting(inst, faded ? RSE::SHADOW_CASTING_SETTING_SHADOWS_ONLY : RSE::ShadowCastingSetting(own));
						}
					}
				}
			}
		}
		Transform3D xf;
		bool have = false;
		if (p.wk >= 0 && wmove) {
			const Array wm = *wmove;
			if (p.wk < wm.size()) {
				xf = Transform3D(wm[p.wk]) * p.offset;
				have = true;
			}
		} else if (move) {
			xf = Transform3D(*move) * p.offset;
			have = true;
		}
		if (have) {
			if (direct_mode && p.direct && n->is_inside_tree()) {
				RenderingServer::get_singleton()->instance_set_transform(static_cast<VisualInstance3D *>(n)->get_instance(), xf);
			} else {
				n->set_global_transform(xf);
			}
			placed++;
		}
	}
	return placed;
}

void FM3Live::set_merged(const PackedInt64Array &p_cars, const Array &p_insts, const PackedInt32Array &p_wk) {
	merged.clear();
	const int n = p_cars.size();
	ERR_FAIL_COND(p_insts.size() != n || p_wk.size() != n);
	merged.reserve(n);
	for (int i = 0; i < n; i++) {
		Merged m;
		m.car = p_cars[i];
		m.inst = p_insts[i];
		m.wk = p_wk[i];
		merged.push_back(m);
	}
}

// Every merged instance at its car's move (wk -1) or its wheel's move this frame; a car or wheel without one this frame
// keeps its last place. Returns the instances placed.
int FM3Live::place_merged(const Dictionary &p_moves, const Dictionary &p_wmoves) {
	RenderingServer *rs = RenderingServer::get_singleton();
	int placed = 0;
	int64_t last_car = INT64_MIN;
	const Variant *move = nullptr;
	const Variant *wmove = nullptr;
	Array wm;
	for (const Merged &m : merged) {
		if (m.car != last_car) {
			last_car = m.car;
			const Variant key = m.car;
			move = p_moves.getptr(key);
			wmove = p_wmoves.getptr(key);
			wm = wmove ? Array(*wmove) : Array();
		}
		if (m.wk < 0) {
			if (move) {
				rs->instance_set_transform(m.inst, Transform3D(*move));
				placed++;
			}
		} else if (m.wk < wm.size()) {
			rs->instance_set_transform(m.inst, Transform3D(wm[m.wk]));
			placed++;
		}
	}
	return placed;
}

static bool fm3_has(const Array &p_a, int p_i) {
	return p_a.size() > p_i && p_a[p_i].get_type() != Variant::NIL;
}

Array FM3Live::bake_arrays(const Array &p_items, bool p_skin) {
	bool has_n = false, has_t = false, has_c = false, has_uv = false, has_uv2 = false, has_c0 = false;
	int c0w = 1;
	for (int k = 0; k < p_items.size(); k++) {
		const Array it = p_items[k];
		const Array a = it[0];
		has_n = has_n || fm3_has(a, Mesh::ARRAY_NORMAL);
		has_t = has_t || fm3_has(a, Mesh::ARRAY_TANGENT);
		has_c = has_c || fm3_has(a, Mesh::ARRAY_COLOR);
		has_uv = has_uv || fm3_has(a, Mesh::ARRAY_TEX_UV);
		has_uv2 = has_uv2 || fm3_has(a, Mesh::ARRAY_TEX_UV2);
		has_c0 = has_c0 || fm3_has(a, Mesh::ARRAY_CUSTOM0);
		if (fm3_has(a, Mesh::ARRAY_CUSTOM0) && a[Mesh::ARRAY_CUSTOM0].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
			// (2026-12-13: one float a vertex, the damage, or two, the cabin's bump UV; until then two became zeros)
			c0w = MAX(c0w, int(PackedFloat32Array(a[Mesh::ARRAY_CUSTOM0]).size() / MAX(1, int(PackedVector3Array(a[Mesh::ARRAY_VERTEX]).size()))));
		}
	}
	PackedVector3Array pos, nrm;
	PackedFloat32Array tan, wts, c0;
	PackedColorArray col;
	PackedVector2Array uv, uv2;
	PackedInt32Array idx, bones;
	for (int k = 0; k < p_items.size(); k++) {
		const Array it = p_items[k];
		const Array a = it[0];
		const Transform3D xf = it[1];
		const int wk = it[2];
		const PackedVector3Array p = a[Mesh::ARRAY_VERTEX];
		const int n = p.size();
		const int base = pos.size();
		const real_t det = xf.basis.determinant();
		const bool flip = det < 0.0;
		const bool rigid = Math::abs(Math::abs(det) - 1.0) < 1e-3;
		const Basis nb = xf.basis.inverse().transposed();
		pos.resize(base + n);
		for (int i = 0; i < n; i++) {
			pos.set(base + i, xf.xform(p[i]));
		}
		if (has_c0) {
			const int c0b = c0.size();
			c0.resize(c0b + n * c0w);
			PackedFloat32Array src;
			if (fm3_has(a, Mesh::ARRAY_CUSTOM0) && a[Mesh::ARRAY_CUSTOM0].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
				src = a[Mesh::ARRAY_CUSTOM0];
			}
			const int sw = n > 0 ? int(src.size() / n) : 0;
			float *cw = c0.ptrw() + c0b;
			const float *sr = src.ptr();
			for (int i = 0; i < n; i++) {
				for (int q = 0; q < c0w; q++) {
					cw[i * c0w + q] = q < sw ? sr[i * sw + q] : 0.0f;
				}
			}
		}
		if (has_n) {
			const int nbs = nrm.size();
			nrm.resize(nbs + n);
			if (fm3_has(a, Mesh::ARRAY_NORMAL)) {
				const PackedVector3Array src = a[Mesh::ARRAY_NORMAL];
				for (int i = 0; i < n; i++) {
					const Vector3 v = nb.xform(src[i]);
					nrm.set(nbs + i, rigid ? v : v.normalized());
				}
			} else {
				for (int i = 0; i < n; i++) {
					nrm.set(nbs + i, Vector3(0, 1, 0));
				}
			}
		}
		if (has_t) {
			const int tb = tan.size();
			tan.resize(tb + n * 4);
			if (fm3_has(a, Mesh::ARRAY_TANGENT)) {
				const PackedFloat32Array src = a[Mesh::ARRAY_TANGENT];
				for (int i = 0; i < n; i++) {
					const Vector3 tv = xf.basis.xform(Vector3(src[i * 4], src[i * 4 + 1], src[i * 4 + 2])).normalized();
					tan.set(tb + i * 4, tv.x);
					tan.set(tb + i * 4 + 1, tv.y);
					tan.set(tb + i * 4 + 2, tv.z);
					tan.set(tb + i * 4 + 3, flip ? -src[i * 4 + 3] : src[i * 4 + 3]);
				}
			} else {
				for (int i = 0; i < n; i++) {
					tan.set(tb + i * 4, 1.0f);
					tan.set(tb + i * 4 + 1, 0.0f);
					tan.set(tb + i * 4 + 2, 0.0f);
					tan.set(tb + i * 4 + 3, 1.0f);
				}
			}
		}
		if (has_c) {
			if (fm3_has(a, Mesh::ARRAY_COLOR)) {
				col.append_array(PackedColorArray(a[Mesh::ARRAY_COLOR]));
			} else {
				const int cb = col.size();
				col.resize(cb + n);
				for (int i = 0; i < n; i++) {
					col.set(cb + i, Color(1, 1, 1, 1));
				}
			}
		}
		if (has_uv) {
			if (fm3_has(a, Mesh::ARRAY_TEX_UV)) {
				uv.append_array(PackedVector2Array(a[Mesh::ARRAY_TEX_UV]));
			} else {
				const int ub = uv.size();
				uv.resize(ub + n);
				for (int i = 0; i < n; i++) {
					uv.set(ub + i, Vector2());
				}
			}
		}
		if (has_uv2) {
			if (fm3_has(a, Mesh::ARRAY_TEX_UV2)) {
				uv2.append_array(PackedVector2Array(a[Mesh::ARRAY_TEX_UV2]));
			} else {
				const int ub = uv2.size();
				uv2.resize(ub + n);
				for (int i = 0; i < n; i++) {
					uv2.set(ub + i, Vector2());
				}
			}
		}
		// (a mirrored offset reverses each triangle's winding, as the GDScript did)
		PackedInt32Array src_i;
		if (fm3_has(a, Mesh::ARRAY_INDEX)) {
			src_i = a[Mesh::ARRAY_INDEX];
		}
		const int ni = src_i.is_empty() ? n : src_i.size();
		const int ib = idx.size();
		idx.resize(ib + ni);
		for (int i = 0; i < ni; i++) {
			int s = i;
			if (flip && i % 3 != 0 && (i - i % 3) + 2 < ni) {
				s = (i % 3 == 1) ? i + 1 : i - 1;
			}
			idx.set(ib + i, base + (src_i.is_empty() ? s : src_i[s]));
		}
		if (p_skin) {
			const int bb = bones.size();
			bones.resize(bb + n * 4);
			wts.resize(bb + n * 4);
			for (int i = 0; i < n; i++) {
				bones.set(bb + i * 4, wk);
				bones.set(bb + i * 4 + 1, 0);
				bones.set(bb + i * 4 + 2, 0);
				bones.set(bb + i * 4 + 3, 0);
				wts.set(bb + i * 4, 1.0f);
				wts.set(bb + i * 4 + 1, 0.0f);
				wts.set(bb + i * 4 + 2, 0.0f);
				wts.set(bb + i * 4 + 3, 0.0f);
			}
		}
	}
	if (pos.is_empty()) {
		return Array();
	}
	Array arr;
	arr.resize(Mesh::ARRAY_MAX);
	arr[Mesh::ARRAY_VERTEX] = pos;
	if (has_n) {
		arr[Mesh::ARRAY_NORMAL] = nrm;
	}
	if (has_t) {
		arr[Mesh::ARRAY_TANGENT] = tan;
	}
	if (has_c) {
		arr[Mesh::ARRAY_COLOR] = col;
	}
	if (has_uv) {
		arr[Mesh::ARRAY_TEX_UV] = uv;
	}
	if (has_uv2) {
		arr[Mesh::ARRAY_TEX_UV2] = uv2;
	}
	arr[Mesh::ARRAY_INDEX] = idx;
	if (has_c0) {
		arr[Mesh::ARRAY_CUSTOM0] = c0;
	}
	if (p_skin) {
		arr[Mesh::ARRAY_BONES] = bones;
		arr[Mesh::ARRAY_WEIGHTS] = wts;
	}
	return arr;
}

static inline double fm3_lerp(double a, double b, double t) {
	return a + (b - a) * t;
}

Array FM3Live::damage_deform(const PackedVector3Array &p_orig, const PackedInt32Array &p_vi, const PackedInt32Array &p_cell,
		const PackedVector3Array &p_fr, const PackedVector3Array &p_dv, const PackedFloat32Array &p_tab, double p_lo, double p_hi, bool p_any) {
	PackedVector3Array out = p_orig;
	PackedFloat32Array amts;
	amts.resize(p_orig.size());
	amts.fill(0.0f);
	int moved = 0;
	if (p_any) {
		const int n = MIN(MIN(p_vi.size(), p_cell.size()), MIN(p_fr.size(), p_dv.size()));
		const float *tab = p_tab.ptr();
		const int ntab = p_tab.size();
		Vector3 *o = out.ptrw();
		float *am = amts.ptrw();
		const Vector3 *src = p_orig.ptr();
		for (int k = 0; k < n; k++) {
			const int c = p_cell[k];
			if (c < 0 || c + 7 >= ntab) {
				continue;
			}
			const Vector3 f = p_fr[k];
			// (first float4 = the cell's corners at y + 1, second at y; components (x0 z0), (x1 z0), (x1 z1), (x0 z1))
			const double l0 = fm3_lerp(tab[c + 4], tab[c], f.y);
			const double l1 = fm3_lerp(tab[c + 5], tab[c + 1], f.y);
			const double l2 = fm3_lerp(tab[c + 6], tab[c + 2], f.y);
			const double l3 = fm3_lerp(tab[c + 7], tab[c + 3], f.y);
			const double amt = CLAMP(CLAMP(fm3_lerp(fm3_lerp(l0, l3, f.z), fm3_lerp(l1, l2, f.z), f.x), 0.0, 1.0), p_lo, p_hi);
			if (amt != 0.0) {
				const int v = p_vi[k];
				am[v] = (float)amt;
				const Vector3 d = p_dv[k];
				if (d != Vector3()) {
					o[v] = src[v] + d * (real_t)amt;
					moved++;
				}
			}
		}
	}
	Array res;
	res.push_back(out);
	res.push_back(amts);
	res.push_back(moved);
	return res;
}

Array FM3Live::set_parts_from(const Array &p_car_parts) {
	static const StringName s_wskin("fm3_wskin_mesh");
	static const StringName s_bmerge("fm3_bmerge_mesh");
	parts.clear();
	Array singles;
	for (int i = 0; i < p_car_parts.size(); i++) {
		const Array part = p_car_parts[i];
		if (part.size() < 8) {
			continue;
		}
		if (part[7].get_type() != Variant::NIL) {
			singles.push_back(part);
			continue;
		}
		Object *o = part[0];
		if (!o) {
			continue;
		}
		MeshInstance3D *mi = Object::cast_to<MeshInstance3D>(o);
		if ((o->has_meta(s_wskin) || o->has_meta(s_bmerge)) && mi && mi->get_mesh().is_null()) {
			continue; // (in its car's wheel skin or merged body)
		}
		Part p;
		p.node = o->get_instance_id();
		p.car = part[1];
		p.offset = part[2];
		p.wk = part[3];
		const int b = part[4];
		p.blur = (b >= 0 && b < 2) ? b : -1;
		VisualInstance3D *vi = Object::cast_to<VisualInstance3D>(o);
		p.direct = vi && vi->get_child_count() == 0 && !String(vi->get_name()).contains("mirror");
		parts.push_back(p);
	}
	return singles;
}

PackedFloat32Array FM3Live::be_floats(const PackedByteArray &p_raw) {
	PackedFloat32Array out;
	const int n = p_raw.size() / 4;
	out.resize(n);
	const uint8_t *s = p_raw.ptr();
	float *o = out.ptrw();
	for (int i = 0; i < n; i++) {
		const uint32_t v = (uint32_t(s[i * 4]) << 24) | (uint32_t(s[i * 4 + 1]) << 16) | (uint32_t(s[i * 4 + 2]) << 8) | uint32_t(s[i * 4 + 3]);
		memcpy(&o[i], &v, 4);
	}
	return out;
}

static inline Vector3i fm3_dmg_key(double x, double y, double z) {
	return Vector3i((int)Math::round(x * 2000.0), (int)Math::round(y * 2000.0), (int)Math::round(z * 2000.0));
}

Array FM3Live::damage_match(const Array &p_sources, const PackedVector3Array &p_verts) {
	HashMap<Vector3i, Vector3> lut;
	// (sources last to first, each overwriting: the first source wins; within one, the later vertex wins, as GDScript's
	// dictionary assignment and Dictionary.merge without overwrite did)
	for (int s = p_sources.size() - 1; s >= 0; s--) {
		const Array src = p_sources[s];
		const PackedFloat32Array pos = src[0];
		const PackedFloat32Array dir = src[1];
		const int n = MIN(pos.size(), dir.size()) / 3;
		const float *pp = pos.ptr();
		const float *dp = dir.ptr();
		HashMap<Vector3i, Vector3> one;
		for (int i = 0; i < n; i++) {
			one[fm3_dmg_key(pp[3 * i], pp[3 * i + 1], pp[3 * i + 2])] = Vector3(dp[3 * i], dp[3 * i + 1], dp[3 * i + 2]);
		}
		for (const KeyValue<Vector3i, Vector3> &kv : one) {
			lut[kv.key] = kv.value;
		}
	}
	PackedFloat32Array dirs;
	dirs.resize(3 * p_verts.size());
	float *o = dirs.ptrw();
	int missed = 0;
	const Vector3 *v = p_verts.ptr();
	for (int i = 0; i < p_verts.size(); i++) {
		const Vector3i k = fm3_dmg_key(v[i].x, v[i].y, v[i].z);
		const Vector3 *d = lut.getptr(k);
		for (int dz = -1; dz <= 1 && d == nullptr; dz++) {
			for (int dy = -1; dy <= 1 && d == nullptr; dy++) {
				for (int dx = -1; dx <= 1 && d == nullptr; dx++) {
					d = lut.getptr(k + Vector3i(dx, dy, dz));
				}
			}
		}
		if (d == nullptr) {
			missed++;
			o[3 * i] = 0.0f;
			o[3 * i + 1] = 0.0f;
			o[3 * i + 2] = 0.0f;
			continue;
		}
		o[3 * i] = d->x;
		o[3 * i + 1] = d->y;
		o[3 * i + 2] = d->z;
	}
	Array out;
	out.push_back(dirs);
	out.push_back(missed);
	return out;
}

Array FM3Live::damage_match_all(const Array &p_sources, const Array &p_part_sources, const Array &p_verts) {
	LocalVector<HashMap<Vector3i, Vector3>> maps;
	maps.resize(p_sources.size());
	for (int s = 0; s < p_sources.size(); s++) {
		const Array src = p_sources[s];
		const PackedFloat32Array pos = src[0];
		const PackedFloat32Array dir = src[1];
		const int n = MIN(pos.size(), dir.size()) / 3;
		const float *pp = pos.ptr();
		const float *dp = dir.ptr();
		maps[s].reserve(n);
		for (int i = 0; i < n; i++) {
			maps[s][fm3_dmg_key(pp[3 * i], pp[3 * i + 1], pp[3 * i + 2])] = Vector3(dp[3 * i], dp[3 * i + 1], dp[3 * i + 2]);
		}
	}
	Array out;
	for (int pi = 0; pi < p_verts.size(); pi++) {
		const PackedVector3Array verts = p_verts[pi];
		const PackedInt32Array srcs = p_part_sources[pi];
		LocalVector<const HashMap<Vector3i, Vector3> *> ms;
		for (int k = 0; k < srcs.size(); k++) {
			if (srcs[k] >= 0 && srcs[k] < (int)maps.size()) {
				ms.push_back(&maps[srcs[k]]);
			}
		}
		// (one key looked up in the sources in order: the first source wins, as the merged dictionary did)
		auto find = [&ms](const Vector3i &k) -> const Vector3 * {
			for (const HashMap<Vector3i, Vector3> *m : ms) {
				const Vector3 *d = m->getptr(k);
				if (d != nullptr) {
					return d;
				}
			}
			return nullptr;
		};
		PackedFloat32Array dirs;
		dirs.resize(3 * verts.size());
		float *o = dirs.ptrw();
		int missed = 0;
		const Vector3 *v = verts.ptr();
		for (int i = 0; i < verts.size(); i++) {
			const Vector3i k = fm3_dmg_key(v[i].x, v[i].y, v[i].z);
			const Vector3 *d = find(k);
			for (int dz = -1; dz <= 1 && d == nullptr; dz++) {
				for (int dy = -1; dy <= 1 && d == nullptr; dy++) {
					for (int dx = -1; dx <= 1 && d == nullptr; dx++) {
						d = find(k + Vector3i(dx, dy, dz));
					}
				}
			}
			if (d == nullptr) {
				missed++;
				o[3 * i] = 0.0f;
				o[3 * i + 1] = 0.0f;
				o[3 * i + 2] = 0.0f;
				continue;
			}
			o[3 * i] = d->x;
			o[3 * i + 1] = d->y;
			o[3 * i + 2] = d->z;
		}
		Array r;
		r.push_back(dirs);
		r.push_back(missed);
		out.push_back(r);
	}
	return out;
}

Dictionary FM3Live::spin_wheels(const Dictionary &p_moves, const Dictionary &p_wmoves, const Dictionary &p_car_inv,
		const Dictionary &p_wheel_inv, const Dictionary &p_hubs, double p_radius) {
	Dictionary out;
	for (const KeyValue<Variant, Variant> &kv : p_wmoves) {
		const Variant &car = kv.key;
		const Variant *mv = p_moves.getptr(car);
		const Variant *ci = p_car_inv.getptr(car);
		const Variant *wi = p_wheel_inv.getptr(car);
		if (mv == nullptr || ci == nullptr || wi == nullptr) {
			continue;
		}
		const Transform3D body = *mv;
		const Transform3D cinv = *ci;
		const Vector3 o = body.xform(cinv.affine_inverse().origin);
		Spin &st = spin_state[(int64_t)car];
		Vector3 axis;
		if (st.has_prev) {
			Vector3 d = o - st.prev;
			const Vector3 up = body.basis.get_column(1).normalized();
			d -= up * d.dot(up);
			const double dist = d.length();
			if (dist > 1e-4 && dist < 10.0) {
				axis = up.cross(d / dist).normalized();
				st.angle = Math::fmod(st.angle + dist / p_radius, Math::TAU);
				st.axis = axis;
				st.has_axis = true;
			}
		}
		st.prev = o;
		st.has_prev = true;
		if (axis == Vector3()) {
			if (!st.has_axis) {
				continue;
			}
			axis = st.axis;
		}
		const Array wm = kv.value;
		const Array winv = *wi;
		const Variant *hv = p_hubs.getptr(car);
		const Array hubs = hv != nullptr ? Array(*hv) : Array();
		Array ws = wm.duplicate();
		for (int k = 0; k < ws.size() && k < winv.size(); k++) {
			const Transform3D w = ws[k];
			const Transform3D pose0 = Transform3D(winv[k]).affine_inverse();
			const Vector3 ref = (w.basis.inverse().xform(axis)).normalized();
			Vector3 axle0;
			double best = -1.0;
			for (int c = 0; c < 3; c++) {
				const Vector3 cn = pose0.basis.get_column(c).normalized();
				const double dt = cn.dot(ref);
				if (Math::abs(dt) > best) {
					best = Math::abs(dt);
					axle0 = dt >= 0.0 ? cn : -cn;
				}
			}
			const Vector3 c0 = k < hubs.size() && hubs[k].get_type() == Variant::VECTOR3 ? Vector3(hubs[k]) : pose0.origin;
			const Transform3D r(Basis(axle0, (real_t)st.angle), Vector3());
			ws[k] = w * Transform3D(Basis(), c0) * r * Transform3D(Basis(), -c0);
		}
		out[car] = ws;
	}
	return out;
}

// The track's shade map (2026-12-14; <scene>_shade.bin: per tile top and lower brightness, then their heights in decimetres, -32768
// none): the cars' window of it, p_n x p_n cells from (p_x0, p_z0), each cell the layer that belongs to the height p_y (under a
// bridge's deck or a tree's crown the lower one, as world_view.gd _shade_raw decides).
void FM3Live::shade_set(const PackedByteArray &p_bin, const PackedInt32Array &p_tiles, int p_tile) {
	shade_bin = p_bin;
	shade_tile = MAX(1, p_tile);
	shade_tiles.clear();
	const int64_t size = int64_t(shade_tile) * shade_tile * 6;
	for (int i = 0; i + 1 < p_tiles.size(); i += 2) {
		if ((i / 2 + 1) * size <= p_bin.size()) {
			shade_tiles[Vector2i(p_tiles[i], p_tiles[i + 1])] = i / 2;
		}
	}
}

PackedByteArray FM3Live::shade_window(int p_x0, int p_z0, int p_n, float p_y) const {
	PackedByteArray out;
	p_n = CLAMP(p_n, 1, 1024);
	out.resize(p_n * p_n);
	uint8_t *o = out.ptrw();
	memset(o, 255, p_n * p_n);
	const int t = shade_tile, t2 = t * t;
	const float lim = (p_y + 1.5f) * 10.0f;
	for (int tz = Math::floor(float(p_z0) / t); tz * t < p_z0 + p_n; tz++) {
		for (int tx = Math::floor(float(p_x0) / t); tx * t < p_x0 + p_n; tx++) {
			const int *at = shade_tiles.getptr(Vector2i(tx, tz));
			if (!at) {
				continue;
			}
			const uint8_t *b = shade_bin.ptr() + int64_t(*at) * t2 * 6;
			const int16_t *h = (const int16_t *)(b + 2 * t2);
			for (int z = MAX(p_z0, tz * t); z < MIN(p_z0 + p_n, (tz + 1) * t); z++) {
				for (int x = MAX(p_x0, tx * t); x < MIN(p_x0 + p_n, (tx + 1) * t); x++) {
					const int i = (z - tz * t) * t + (x - tx * t);
					const bool low = h[i] != -32768 && h[t2 + i] != -32768 && h[i] > lim;
					o[(z - p_z0) * p_n + (x - p_x0)] = b[low ? t2 + i : i];
				}
			}
		}
	}
	return out;
}

void FM3Live::profile_enable(bool p_on) {
	RS::get_singleton()->set_frame_profiling_enabled(p_on);
}

Array FM3Live::profile() {
	Array out;
	Vector<RenderingServerTypes::FrameProfileArea> areas = RS::get_singleton()->get_frame_profile();
	for (int i = 0; i < areas.size(); i++) {
		Array a;
		a.push_back(areas[i].name);
		a.push_back(areas[i].gpu_msec);
		a.push_back(areas[i].cpu_msec);
		out.push_back(a);
	}
	return out;
}
