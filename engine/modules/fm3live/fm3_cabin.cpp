#include "fm3_cabin.h"

#include "core/io/file_access.h"
#include "core/object/callable_mp.h"
#include "servers/rendering/rendering_server.h"
#include "core/object/class_db.h"

bool FM3Cabin::setup(const String &p_dir, int p_size) {
	RD *rd = RD::get_singleton();
	if (rd == nullptr) {
		last_error = "no rendering device";
		return false;
	}
	stop();
	Vector<RD::ShaderStageSPIRVData> st;
	for (int i = 0; i < 2; i++) {
		RD::ShaderStageSPIRVData d;
		d.shader_stage = i ? RD::SHADER_STAGE_FRAGMENT : RD::SHADER_STAGE_VERTEX;
		String err;
		const String f = p_dir.path_join(i ? "cabin_frag.glsl" : "cabin_vert.glsl");
		d.spirv = rd->shader_compile_spirv_from_source(d.shader_stage, FileAccess::get_file_as_string(f), RD::SHADER_LANGUAGE_GLSL, &err);
		if (d.spirv.is_empty()) {
			last_error = f + ": " + (err.is_empty() ? String("no SPIR-V") : err);
			return false;
		}
		st.push_back(d);
	}
	shader = rd->shader_create_from_spirv(st, "fm3_cabin");
	RD::TextureFormat tf;
	tf.width = tf.height = p_size;
	tf.format = RD::DATA_FORMAT_R16G16_UNORM; // (the game's: 16_16 fixed)
	tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_COLOR_ATTACHMENT_BIT | RD::TEXTURE_USAGE_CAN_COPY_FROM_BIT;
	color = rd->texture_create(tf, RD::TextureView());
	tf.format = RD::DATA_FORMAT_D32_SFLOAT;
	tf.usage_bits = RD::TEXTURE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT;
	depth = rd->texture_create(tf, RD::TextureView());
	fb = rd->framebuffer_create({ color, depth });
	RD::VertexAttribute va;
	va.location = 0;
	va.format = RD::DATA_FORMAT_R32G32B32_SFLOAT;
	va.stride = 12;
	vformat = rd->vertex_format_create({ va });
	RD::PipelineDepthStencilState ds;
	ds.enable_depth_test = ds.enable_depth_write = true;
	ds.depth_compare_operator = RD::COMPARE_OP_LESS;
	for (int i = 0; i < 3; i++) {
		RD::PipelineRasterizationState rs;
		rs.cull_mode = i == 0 ? RD::POLYGON_CULL_DISABLED : (i == 1 ? RD::POLYGON_CULL_FRONT : RD::POLYGON_CULL_BACK);
		pipe[i] = rd->render_pipeline_create(shader, rd->framebuffer_get_format(fb), vformat, RD::RENDER_PRIMITIVE_TRIANGLES, rs, RD::PipelineMultisampleState(), ds,
				RD::PipelineColorBlendState::create_disabled());
		if (pipe[i].is_null()) {
			last_error = "pipeline";
			return false;
		}
	}
	return true;
}

void FM3Cabin::_part_free(Part &p) {
	RD *rd = RD::get_singleton();
	for (RID *r : { &p.vbuf, &p.ibuf }) { // (the arrays go with their buffers)
		if (r->is_valid() && rd) {
			rd->free_rid(*r);
		}
	}
	p = Part();
}

void FM3Cabin::set_part(int p_part, const PackedVector3Array &p_verts, const PackedInt32Array &p_indices) {
	ERR_FAIL_INDEX(p_part, PARTS);
	RD *rd = RD::get_singleton();
	Part &p = parts[p_part];
	_part_free(p);
	if (p_verts.is_empty() || p_indices.size() < 3 || shader.is_null()) {
		return;
	}
	Vector<uint8_t> b;
	b.resize(p_verts.size() * 12);
	float *w = (float *)b.ptrw();
	for (int i = 0; i < p_verts.size(); i++) {
		w[i * 3] = p_verts[i].x;
		w[i * 3 + 1] = p_verts[i].y;
		w[i * 3 + 2] = p_verts[i].z;
	}
	p.vbuf = rd->vertex_buffer_create(b.size(), b);
	p.varr = rd->vertex_array_create(p_verts.size(), vformat, { p.vbuf });
	p.ibuf = rd->index_buffer_create(p_indices.size(), RD::INDEX_BUFFER_FORMAT_UINT32, p_indices.to_byte_array());
	p.iarr = rd->index_array_create(p.ibuf, 0, p_indices.size());
}

void FM3Cabin::render(const Array &p_to_clip) {
	// (2026-12-20: drawn on the render thread; from the main thread it failed with --render-thread separate)
	RenderingServer::get_singleton()->call_on_render_thread(callable_mp(this, &FM3Cabin::_render_now).bind(p_to_clip.duplicate()));
}

void FM3Cabin::_render_now(const Array &p_to_clip) {
	RD *rd = RD::get_singleton();
	if (pipe[cull].is_null()) {
		return;
	}
	RD::DrawListID dl = rd->draw_list_begin(fb, RD::DRAW_CLEAR_ALL, { Color(1, 1, 1, 1) }, 1.0f, 0);
	rd->draw_list_bind_render_pipeline(dl, pipe[cull]);
	for (int i = 0; i < MIN(int(PARTS), p_to_clip.size()); i++) {
		if (parts[i].varr.is_null() || p_to_clip[i].get_type() != Variant::TRANSFORM3D) {
			continue;
		}
		const Transform3D t = p_to_clip[i];
		float m[16] = {};
		for (int c = 0; c < 4; c++) {
			const Vector3 v = c < 3 ? t.basis.get_column(c) : t.origin;
			m[c * 4] = v.x;
			m[c * 4 + 1] = v.y;
			m[c * 4 + 2] = v.z;
		}
		m[15] = 1.0f;
		rd->draw_list_bind_vertex_array(dl, parts[i].varr);
		rd->draw_list_bind_index_array(dl, parts[i].iarr);
		rd->draw_list_set_push_constant(dl, m, sizeof(m));
		rd->draw_list_draw(dl, true);
	}
	rd->draw_list_end();
}

void FM3Cabin::stop() {
	RD *rd = RD::get_singleton();
	if (rd == nullptr) {
		return;
	}
	for (int i = 0; i < PARTS; i++) {
		_part_free(parts[i]);
	}
	for (RID *r : { &shader, &color, &depth }) { // (the pipelines and the framebuffer go with them)
		if (r->is_valid()) {
			rd->free_rid(*r);
		}
		*r = RID();
	}
	fb = RID();
	pipe[0] = pipe[1] = pipe[2] = RID();
}

FM3Cabin::~FM3Cabin() {
	stop();
}

void FM3Cabin::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "dir", "size"), &FM3Cabin::setup);
	ClassDB::bind_method(D_METHOD("set_part", "part", "vertices", "indices"), &FM3Cabin::set_part);
	ClassDB::bind_method(D_METHOD("set_cull", "cull"), &FM3Cabin::set_cull);
	ClassDB::bind_method(D_METHOD("render", "to_clip"), &FM3Cabin::render);
	ClassDB::bind_method(D_METHOD("get_texture"), &FM3Cabin::get_texture);
	ClassDB::bind_method(D_METHOD("get_error"), &FM3Cabin::get_error);
	ClassDB::bind_method(D_METHOD("stop"), &FM3Cabin::stop);
}
