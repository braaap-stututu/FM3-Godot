// FM3Post (2026-12-12, STATIC-WORLD.md "The game's final pass in the engine"): the game's bloom, exposure and tone curve
// in the place of Godot's tonemapper, for the views named by set_views. It reads the scene before it is clipped to the
// 8-bit picture. Shaders: res://static/post_*.glsl. Render thread = main thread only.
#pragma once

#include "core/math/color.h"
#include "core/object/ref_counted.h"
#include "core/templates/hash_map.h"
#include "core/templates/local_vector.h"
#include "core/variant/typed_array.h"
#include "servers/rendering/rendering_device.h"

class RenderDataRD;

class FM3Post : public RefCounted {
	GDCLASS(FM3Post, RefCounted);

	static const int LEVELS = 5;

	struct View { // one picture's bloom textures
		Size2i size; // (the picture's)
		Size2i lsize[LEVELS];
		RID level[LEVELS]; // the bright pass, then its blurs at half the size each
		RID bloom[2]; // the merged levels: this frame's and the last one's (the bright pass adds it)
		int cur = 0;
		bool fresh = true;
		RID bright_set[2], blur_set[LEVELS], merge_set[2], final_set[2], lum_set;
		RID src;
	};
	struct Params { // std430 push constant
		float white, black, gamma_inv, boost;
		float desat, s_scale, persist, cutoff;
		float scale, toe, bloom, pad;
		float size[2], src[2];
		float tint[4], luma[4]; // (DesatPostMod, DesatLuminosity)
	};

	RID bright_shader, blur_shader, merge_shader, lum_shader, final_shader;
	RID bright_pipe, blur_pipe, merge_pipe, lum_pipe;
	HashMap<int64_t, RID> final_pipes;
	RID linear, nearest, lum_buf;
	HashMap<RID, View> views; // by render target
	RID main_target;
	Params params = {};
	bool lum_pending = false;
	float lum = -1.0f;
	int lum_count = 0;
	uint64_t frames = 0;
	String last_error;

	static FM3Post *active;
	static bool _hook(RID p_target, RID p_color, RID p_dest_fb, Size2i p_color_size);

	bool _compile(const String &p_dir, const Vector<String> &p_files, RID &r_shader);
	bool _run(RID p_target, RID p_color, RID p_dest_fb, Size2i p_color_size);
	void _view_make(View &v, RID p_color, Size2i p_size);
	void _view_free(View &v);
	void _lum_read(const Vector<uint8_t> &p_data);

protected:
	static void _bind_methods();

public:
	bool setup(const String &p_dir);
	void set_views(const TypedArray<RID> &p_viewports, int p_main);
	void set_curve(float p_white, float p_black, float p_gamma_inv, float p_boost);
	void set_look(float p_desat, float p_scale, float p_toe); // (toe 2 / 3: the scene / 4, the bloom alone, for tests)
	void set_tint(const Vector3 &p_tint, const Vector3 &p_luma); // (the final pass's pc2 and pc1)
	void set_bloom(bool p_on, float p_cutoff, float p_scale, float p_persist);
	Vector2 get_luminance() const; // (the scene's mean in the game's units, how many were read)
	String get_error() const { return last_error; }
	int64_t get_frames() const { return frames; }
	void stop();
	~FM3Post();
};
