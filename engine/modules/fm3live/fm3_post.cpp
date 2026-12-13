#include "fm3_post.h"

#include "core/io/file_access.h"
#include "core/object/callable_mp.h"
#include "core/object/class_db.h"
#include "core/os/os.h"
#include "servers/rendering/renderer_rd/renderer_scene_render_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/render_data_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/render_scene_buffers_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/render_scene_data_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/texture_storage.h"
#include "servers/rendering/rendering_server.h"

FM3Post *FM3Post::active = nullptr;

static RD::Uniform uni1(RD::UniformType p_type, int p_binding, RID p_id) {
	RD::Uniform u;
	u.uniform_type = p_type;
	u.binding = p_binding;
	u.append_id(p_id);
	return u;
}

static RD::Uniform uni_tex(int p_binding, RID p_sampler, RID p_texture) {
	RD::Uniform u;
	u.uniform_type = RD::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE;
	u.binding = p_binding;
	u.append_id(p_sampler);
	u.append_id(p_texture);
	return u;
}

bool FM3Post::_compile(const String &p_dir, const Vector<String> &p_files, RID &r_shader, const String &p_defines) {
	RD *rd = RD::get_singleton();
	const String common = p_defines + FileAccess::get_file_as_string(p_dir.path_join("post_common.glsl"));
	const String glow = FileAccess::get_file_as_string(p_dir.path_join("post_glow.glsl"));
	Vector<RD::ShaderStageSPIRVData> st;
	for (const String &f : p_files) {
		RD::ShaderStageSPIRVData d;
		d.shader_stage = f.ends_with("_vert.glsl") ? RD::SHADER_STAGE_VERTEX : (f.ends_with("_frag.glsl") ? RD::SHADER_STAGE_FRAGMENT : RD::SHADER_STAGE_COMPUTE);
		String err;
		d.spirv = rd->shader_compile_spirv_from_source(d.shader_stage, "#version 450\n" + common + (f == "post_bright.glsl" || f == "post_frag.glsl" ? glow : String()) + FileAccess::get_file_as_string(p_dir.path_join(f)), RD::SHADER_LANGUAGE_GLSL, &err);
		if (d.spirv.is_empty()) {
			last_error = f + ": " + (err.is_empty() ? String("no SPIR-V") : err);
			return false;
		}
		st.push_back(d);
	}
	r_shader = rd->shader_create_from_spirv(st, p_files[0]);
	if (r_shader.is_null()) {
		last_error = p_files[0] + ": shader_create_from_spirv failed";
	}
	return r_shader.is_valid();
}

bool FM3Post::setup(const String &p_dir) {
	RD *rd = RD::get_singleton();
	if (rd == nullptr) {
		last_error = "no rendering device";
		return false;
	}
	if (!_compile(p_dir, { "post_bright.glsl" }, bright_shader) || !_compile(p_dir, { "post_blur.glsl" }, blur_shader) ||
			!_compile(p_dir, { "post_merge.glsl" }, merge_shader) || !_compile(p_dir, { "post_lum.glsl" }, lum_shader) ||
			!_compile(p_dir, { "post_vert.glsl", "post_frag.glsl" }, final_shader)) {
		return false;
	}
	bright_pipe = rd->compute_pipeline_create(bright_shader);
	blur_pipe = rd->compute_pipeline_create(blur_shader);
	merge_pipe = rd->compute_pipeline_create(merge_shader);
	lum_pipe = rd->compute_pipeline_create(lum_shader);
	RD::SamplerState ss;
	nearest = rd->sampler_create(ss);
	ss.mag_filter = ss.min_filter = RD::SAMPLER_FILTER_LINEAR;
	linear = rd->sampler_create(ss);
	const float z[4] = {};
	lum_buf = rd->storage_buffer_create(16, Span<uint8_t>((const uint8_t *)z, 16));
	params.white = 0.942f;
	set_tint(Vector3(1, 1, 1), Vector3(0.2126, 0.7152, 0.0722));
	params.gamma_inv = params.desat = params.s_scale = params.toe = 1.0f;
	const float zs[12] = {};
	sun_buf = rd->storage_buffer_create(sizeof(zs), Span<uint8_t>((const uint8_t *)zs, sizeof(zs)));
	for (int i = 0; i < 2; i++) {
		if (!_compile(p_dir, { "post_sun.glsl" }, sun_shader[i], i ? "#define DEPTH_MS\n" : "")) {
			return false;
		}
		sun_pipe[i] = rd->compute_pipeline_create(sun_shader[i]);
	}
	no_tex = RendererRD::TextureStorage::get_singleton()->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_BLACK);
	active = this;
	fm3_post_hook = _hook;
	return true;
}

void FM3Post::set_views(const TypedArray<RID> &p_viewports, int p_main) {
	HashMap<RID, View> old(views);
	views.clear();
	main_target = RID();
	for (int i = 0; i < p_viewports.size(); i++) {
		const RID t = RenderingServer::get_singleton()->viewport_get_render_target(p_viewports[i]);
		if (t.is_null()) {
			continue;
		}
		View *o = old.getptr(t);
		views[t] = o ? *o : View();
		if (o) {
			old.erase(t);
		}
		if (i == p_main) {
			main_target = t;
		}
		views[t].index = MIN(i, 7);
	}
	for (KeyValue<RID, View> &kv : old) {
		_view_free(kv.value);
	}
}

void FM3Post::set_curve(float p_white, float p_black, float p_gamma_inv, float p_boost) {
	params.white = p_white;
	params.black = p_black;
	params.gamma_inv = p_gamma_inv;
	params.boost = p_boost;
}

void FM3Post::set_tint(const Vector3 &p_tint, const Vector3 &p_luma) {
	for (int i = 0; i < 3; i++) {
		params.tint[i] = p_tint[i];
		params.luma[i] = p_luma[i];
	}
}

void FM3Post::set_look(float p_desat, float p_scale, float p_toe) {
	params.desat = p_desat;
	params.s_scale = p_scale;
	params.toe = p_toe;
}

void FM3Post::set_bloom(bool p_on, float p_cutoff, float p_scale, float p_persist) {
	params.bloom = p_on ? 1.0f : 0.0f;
	params.cutoff = p_cutoff;
	params.scale = p_scale;
	params.persist = p_persist;
}

Vector2 FM3Post::get_luminance() const {
	return Vector2(lum, lum_count);
}

void FM3Post::_lum_read(const Vector<uint8_t> &p_data) {
	lum_pending = false;
	if (p_data.size() >= 4) {
		lum = *(const float *)p_data.ptr();
		lum_count++;
	}
}

void FM3Post::_view_free(View &v) {
	RD *rd = RD::get_singleton();
	for (int i = 0; i < LEVELS; i++) { // (the sets go with their textures)
		if (v.level[i].is_valid()) {
			rd->free_rid(v.level[i]);
		}
	}
	for (int i = 0; i < 2; i++) {
		if (v.bloom[i].is_valid()) {
			rd->free_rid(v.bloom[i]);
		}
	}
	if (v.sun_ubo.is_valid()) {
		rd->free_rid(v.sun_ubo);
	}
	const int index = v.index;
	v = View();
	v.index = index;
}

void FM3Post::set_sun(const Dictionary &p_sun, RID p_texture) {
	sun = Sun();
	for (KeyValue<RID, View> &kv : views) { // (made again with the texture)
		for (RID &g : kv.value.glow_set) {
			if (g.is_valid() && RD::get_singleton()->uniform_set_is_valid(g)) {
				RD::get_singleton()->free_rid(g);
			}
			g = RID();
		}
	}
	if (p_sun.is_empty() || p_texture.is_null()) {
		return;
	}
	sun.tex = p_texture;
	sun.pos = p_sun["pos"];
	sun.x = p_sun["x"];
	sun.y = p_sun["y"];
	sun.sphere = p_sun["sphere"];
	sun.radius = p_sun["radius"];
	sun.half_x = p_sun["half_x"];
	sun.half_y = p_sun["half_y"];
	const PackedFloat32Array a = p_sun["uv"];
	for (int i = 0; i < 6 && i < a.size(); i++) {
		sun.uv[i] = a[i];
	}
	sun.smin = p_sun["min"];
	sun.smax = p_sun["max"];
	sun.decay = p_sun["decay"];
	sun.scale = p_sun["scale"];
	sun.brightness = p_sun["brightness"];
	sun.on = sun.scale > 0.0f && sun.smax > sun.smin;
}

bool FM3Post::_sun_view(View &v, bool p_main, const RenderDataRD *p_data) {
	RD *rd = RD::get_singleton();
	SunView u = {};
	bool run = false;
	RID depth;
	if (sun.on && p_data != nullptr && p_data->scene_data != nullptr && p_data->render_buffers.is_valid()) {
		const Projection &pr = p_data->scene_data->cam_projection;
		const Basis to_view = p_data->scene_data->cam_transform.basis.inverse();
		if (p_main) { // (the game's terms, from the main picture's camera: cos of the sun's angle, the sphere's samples in view)
			const float d = -to_view.xform(sun.sphere).normalized().z;
			const float a = CLAMP(3.0f * d - 2.0f, 0.0f, 1.0f);
			sun_weight = a * (1.0f + CLAMP((a - 2.0f / 3.0f) * 3.0f, 0.0f, 1.0f));
			const float fov = 2.0f * Math::atan(1.0f / pr.columns[1][1]);
			const float zoom = Math::rad_to_deg(fov) / 45.0f;
			const float px = 360.0f * pr.columns[1][1] * sun.radius / sun.sphere.length(); // (its radius in the middle of 720 lines)
			// (4 samples a pixel, x 0.6: REGPU_ZPD_SCALE, the recomp's count against the console's footage)
			sun_area = 0.6f * 4.0f * Math::PI * px * px / MAX(d * d * d, 0.05f) * 4.0f / Math::PI * fov * zoom * zoom;
		}
		const Vector3 c = to_view.xform(sun.pos), x = to_view.xform(sun.x), y = to_view.xform(sun.y), s = to_view.xform(sun.sphere);
		for (int i = 0; i < 3; i++) {
			u.c[i] = c[i];
			u.x[i] = x[i];
			u.y[i] = y[i];
			u.sph[i] = s[i];
			u.uv0[i] = sun.uv[i];
			u.uv1[i] = sun.uv[3 + i];
		}
		u.c[3] = 1.0f;
		u.x[3] = sun.half_x;
		u.y[3] = sun.half_y;
		u.sph[3] = sun.radius;
		u.proj[0] = pr.columns[0][0];
		u.proj[1] = pr.columns[1][1];
		u.proj[2] = pr.columns[2][0];
		u.proj[3] = pr.columns[2][1];
		u.terms[0] = sun_weight;
		u.terms[1] = sun_area;
		u.terms[2] = sun.smin * sun.smin;
		u.terms[3] = sun.smax * sun.smax;
		if (p_main) { // (the game's share a frame, at its 60 a second)
			const uint64_t now = OS::get_singleton()->get_ticks_usec();
			const double dt = sun_time ? MIN((now - sun_time) / 1000000.0, 0.25) : 1.0;
			sun_time = now;
			u.misc[0] = 1.0 - Math::pow(1.0 - CLAMP((double)sun.decay, 0.0, 0.999), dt * 60.0);
		}
		u.misc[1] = sun.scale;
		u.misc[2] = sun.brightness;
		u.misc[3] = v.index;
		const float z = -1500.0f; // (nearer than that covers the sun; the sky's dome does not)
		u.dep[0] = 0.5f - 0.5f * (pr.columns[2][2] * z + pr.columns[3][2]) / -z; // (Godot's reversed depth)
		u.dep[1] = p_main ? 1.0f : 0.0f;
		u.dep[2] = MIN(views.size(), 8u);
		depth = p_data->render_buffers->get_msaa_3d() != RSE::VIEWPORT_MSAA_DISABLED ? p_data->render_buffers->get_depth_msaa() : p_data->render_buffers->get_depth_texture();
		run = depth.is_valid();
	}
	if (v.sun_ubo.is_null()) {
		v.sun_ubo = rd->uniform_buffer_create(sizeof(SunView));
	}
	rd->buffer_update(v.sun_ubo, 0, sizeof(SunView), &u);
	if (v.glow_set[0].is_null() || !rd->uniform_set_is_valid(v.glow_set[0])) {
		RID t = sun.on ? RendererRD::TextureStorage::get_singleton()->texture_get_rd_texture(sun.tex, false) : RID();
		for (int i = 0; i < 2; i++) {
			v.glow_set[i] = rd->uniform_set_create(Vector<RD::Uniform>({ uni1(RD::UNIFORM_TYPE_STORAGE_BUFFER, 0, sun_buf), uni1(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 1, v.sun_ubo), uni_tex(2, linear, t.is_valid() ? t : no_tex) }), i ? final_shader : bright_shader, 1);
		}
	}
	if (run && (v.sun_depth != depth || v.sun_set.is_null() || !rd->uniform_set_is_valid(v.sun_set))) {
		if (v.sun_set.is_valid() && rd->uniform_set_is_valid(v.sun_set)) {
			rd->free_rid(v.sun_set);
		}
		const int ms = rd->texture_get_format(depth).samples != RD::TEXTURE_SAMPLES_1;
		v.sun_depth = depth;
		v.sun_set = rd->uniform_set_create(Vector<RD::Uniform>({ uni_tex(0, nearest, depth), uni1(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, sun_buf), uni1(RD::UNIFORM_TYPE_UNIFORM_BUFFER, 2, v.sun_ubo) }), sun_shader[ms], 0);
	}
	return run && v.sun_set.is_valid();
}

void FM3Post::_view_make(View &v, RID p_color, Size2i p_size) {
	RD *rd = RD::get_singleton();
	const bool same = v.size == p_size && v.level[0].is_valid();
	if (same && v.src == p_color && rd->uniform_set_is_valid(v.bright_set[0]) && rd->uniform_set_is_valid(v.final_set[0])) {
		return;
	}
	if (!same) {
		_view_free(v);
		v.size = p_size;
		// (the game: 320 x 192 for its 1280 x 720 picture; the same texel size on ours, whatever its shape)
		const Size2i s0(MAX(16, int(Math::round(p_size.x * 180.0 / p_size.y))), 192);
		RD::TextureFormat tf;
		tf.format = RD::DATA_FORMAT_R16G16B16A16_SFLOAT;
		tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT | RD::TEXTURE_USAGE_CAN_COPY_TO_BIT;
		for (int i = 0; i < LEVELS; i++) {
			v.lsize[i] = Size2i(MAX(1, s0.x >> i), s0.y >> i);
			tf.width = v.lsize[i].x;
			tf.height = v.lsize[i].y;
			v.level[i] = rd->texture_create(tf, RD::TextureView());
		}
		tf.width = s0.x;
		tf.height = s0.y;
		for (int i = 0; i < 2; i++) {
			v.bloom[i] = rd->texture_create(tf, RD::TextureView());
			rd->texture_clear(v.bloom[i], Color(0, 0, 0, 0), 0, 1, 0, 1);
		}
	}
	v.src = p_color;
	// (a set still valid from before is freed first: the picture's texture changed)
	for (RID *r : { &v.bright_set[0], &v.bright_set[1], &v.final_set[0], &v.final_set[1] }) {
		if (r->is_valid() && rd->uniform_set_is_valid(*r)) {
			rd->free_rid(*r);
		}
		*r = RID();
	}
	for (int i = 0; i < 2; i++) {
		// bright: the picture, the last frame's bloom -> level 0
		v.bright_set[i] = rd->uniform_set_create(Vector<RD::Uniform>({ uni_tex(0, linear, p_color), uni_tex(1, linear, v.bloom[1 - i]), uni1(RD::UNIFORM_TYPE_IMAGE, 2, v.level[0]) }), bright_shader, 0);
		v.final_set[i] = rd->uniform_set_create(Vector<RD::Uniform>({ uni_tex(0, nearest, p_color), uni_tex(1, linear, v.bloom[i]) }), final_shader, 0);
	}
	if (!same) {
		for (int i = 1; i < LEVELS; i++) {
			v.blur_set[i] = rd->uniform_set_create(Vector<RD::Uniform>({ uni_tex(0, linear, v.level[i - 1]), uni1(RD::UNIFORM_TYPE_IMAGE, 1, v.level[i]) }), blur_shader, 0);
		}
		for (int i = 0; i < 2; i++) {
			Vector<RD::Uniform> us;
			for (int l = 0; l < LEVELS; l++) {
				us.push_back(uni_tex(l, linear, v.level[l]));
			}
			us.push_back(uni1(RD::UNIFORM_TYPE_IMAGE, LEVELS, v.bloom[i]));
			v.merge_set[i] = rd->uniform_set_create(us, merge_shader, 0);
		}
		v.lum_set = rd->uniform_set_create(Vector<RD::Uniform>({ uni_tex(0, linear, v.level[0]), uni1(RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, lum_buf) }), lum_shader, 0);
	}
}

bool FM3Post::_hook(RID p_target, RID p_color, RID p_dest_fb, Size2i p_color_size, const RenderDataRD *p_data) {
	return active != nullptr && active->_run(p_target, p_color, p_dest_fb, p_color_size, p_data);
}

bool FM3Post::_run(RID p_target, RID p_color, RID p_dest_fb, Size2i p_color_size, const RenderDataRD *p_data) {
	View *vp = views.getptr(p_target);
	if (vp == nullptr || p_color_size.x < 16 || p_color_size.y < 16) {
		return false;
	}
	View &v = *vp;
	RD *rd = RD::get_singleton();
	_view_make(v, p_color, p_color_size);
	Params p = params;
	p.src[0] = p_color_size.x;
	p.src[1] = p_color_size.y;
	const bool want_lum = p_target == main_target && !lum_pending;
	const bool bloom = params.bloom > 0.0f;
	if (_sun_view(v, p_target == main_target, p_data)) {
		RD::ComputeListID cl = rd->compute_list_begin();
		rd->compute_list_bind_compute_pipeline(cl, sun_pipe[rd->texture_get_format(v.sun_depth).samples != RD::TEXTURE_SAMPLES_1]);
		rd->compute_list_bind_uniform_set(cl, v.sun_set, 0);
		rd->compute_list_set_push_constant(cl, &p, sizeof(Params));
		rd->compute_list_dispatch(cl, 1, 1, 1);
		rd->compute_list_end();
	}
	if (bloom || want_lum) {
		v.cur = 1 - v.cur;
		RD::ComputeListID cl = rd->compute_list_begin();
		auto pass = [&](RID p_pipe, RID p_set, Size2i p_size, int p_group) {
			p.size[0] = p_size.x;
			p.size[1] = p_size.y;
			rd->compute_list_bind_compute_pipeline(cl, p_pipe);
			rd->compute_list_bind_uniform_set(cl, p_set, 0);
			if (p_pipe == bright_pipe) {
				rd->compute_list_bind_uniform_set(cl, v.glow_set[0], 1);
			}
			rd->compute_list_set_push_constant(cl, &p, sizeof(Params));
			rd->compute_list_dispatch(cl, (p_size.x + p_group - 1) / p_group, (p_size.y + p_group - 1) / p_group, 1);
		};
		pass(bright_pipe, v.bright_set[v.cur], v.lsize[0], 8);
		rd->compute_list_add_barrier(cl);
		if (want_lum) {
			pass(lum_pipe, v.lum_set, Size2i(1, 1), 1);
		}
		if (bloom) {
			for (int i = 1; i < LEVELS; i++) {
				pass(blur_pipe, v.blur_set[i], v.lsize[i], 8);
				rd->compute_list_add_barrier(cl);
			}
			pass(merge_pipe, v.merge_set[v.cur], v.lsize[0], 8);
		}
		rd->compute_list_end();
		if (want_lum) {
			lum_pending = true;
			if (rd->buffer_get_data_async(lum_buf, callable_mp(this, &FM3Post::_lum_read), 0, 16) != OK) {
				lum_pending = false;
			}
		}
	}
	const RD::FramebufferFormatID fmt = rd->framebuffer_get_format(p_dest_fb);
	const RID *pf = final_pipes.getptr(fmt);
	if (!pf) {
		RD::PipelineMultisampleState ms;
		ms.sample_count = rd->framebuffer_format_get_texture_samples(fmt, 0);
		final_pipes[fmt] = rd->render_pipeline_create(final_shader, fmt, RD::INVALID_ID, RD::RENDER_PRIMITIVE_TRIANGLES, RD::PipelineRasterizationState(), ms,
				RD::PipelineDepthStencilState(), RD::PipelineColorBlendState::create_disabled());
		pf = final_pipes.getptr(fmt);
	}
	if (pf->is_null()) {
		return false;
	}
	RD::DrawListID dl = rd->draw_list_begin(p_dest_fb, RD::DRAW_IGNORE_COLOR_ALL);
	rd->draw_list_bind_render_pipeline(dl, *pf);
	rd->draw_list_bind_uniform_set(dl, v.final_set[v.cur], 0);
	rd->draw_list_bind_uniform_set(dl, v.glow_set[1], 1);
	rd->draw_list_set_push_constant(dl, &p, sizeof(Params));
	rd->draw_list_draw(dl, false, 1, 3);
	rd->draw_list_end();
	frames++;
	return true;
}

void FM3Post::stop() {
	if (active == this) {
		active = nullptr;
		fm3_post_hook = nullptr;
	}
	RD *rd = RD::get_singleton();
	if (rd == nullptr) {
		return;
	}
	for (KeyValue<RID, View> &kv : views) {
		_view_free(kv.value);
	}
	views.clear();
	for (RID *r : { &bright_shader, &blur_shader, &merge_shader, &lum_shader, &final_shader, &sun_shader[0], &sun_shader[1], &linear, &nearest, &lum_buf, &sun_buf }) { // (the pipelines go with them)
		if (r->is_valid()) {
			rd->free_rid(*r);
			*r = RID();
		}
	}
	final_pipes.clear();
}

FM3Post::~FM3Post() {
	stop();
}

void FM3Post::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "dir"), &FM3Post::setup);
	ClassDB::bind_method(D_METHOD("set_views", "viewports", "main"), &FM3Post::set_views);
	ClassDB::bind_method(D_METHOD("set_curve", "white", "black", "gamma_inv", "boost"), &FM3Post::set_curve);
	ClassDB::bind_method(D_METHOD("set_tint", "tint", "luma"), &FM3Post::set_tint);
	ClassDB::bind_method(D_METHOD("set_look", "desat", "scale", "toe"), &FM3Post::set_look);
	ClassDB::bind_method(D_METHOD("set_bloom", "on", "cutoff", "scale", "persist"), &FM3Post::set_bloom);
	ClassDB::bind_method(D_METHOD("set_sun", "sun", "texture"), &FM3Post::set_sun);
	ClassDB::bind_method(D_METHOD("get_luminance"), &FM3Post::get_luminance);
	ClassDB::bind_method(D_METHOD("get_error"), &FM3Post::get_error);
	ClassDB::bind_method(D_METHOD("get_frames"), &FM3Post::get_frames);
	ClassDB::bind_method(D_METHOD("stop"), &FM3Post::stop);
}
