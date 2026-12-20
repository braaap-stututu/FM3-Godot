// FM3Cabin (2026-12-12, STATIC-WORLD.md "The sun in the cabin"): the player's cabin shadow map as the game draws it in-car:
// the car's parts (all but the steering wheel, the needles and the glass) along the sun into depth and depth squared, read
// by fm3_cockpit_prt.gdshader with the game's variance test. Shaders: res://static/cabin_*.glsl. Main thread = render thread.
#pragma once

#include "core/object/ref_counted.h"
#include "core/variant/array.h"
#include "servers/rendering/rendering_device.h"

class FM3Cabin : public RefCounted {
	GDCLASS(FM3Cabin, RefCounted);

	static const int PARTS = 8;
	struct Part {
		RID vbuf, varr, ibuf, iarr;
	};
	Part parts[PARTS];
	RID shader, pipe[3], color, depth, fb;
	int64_t vformat = 0;
	int cull = 0;
	String last_error;

	void _part_free(Part &p);

protected:
	static void _bind_methods();

public:
	bool setup(const String &p_dir, int p_size);
	// (part 0 = the cabin, rigid; the others = what moves in it)
	void set_part(int p_part, const PackedVector3Array &p_verts, const PackedInt32Array &p_indices);
	void set_cull(int p_cull) { cull = CLAMP(p_cull, 0, 2); } // (0 none, 1 front, 2 back)
	void render(const Array &p_to_clip); // (a Transform3D a part: its vertices to x, y -1..1 and z 0..1; null = not drawn)
	void _render_now(const Array &p_to_clip); // (render() on the render thread: called there at once, or queued with --render-thread separate)
	RID get_texture() const { return color; }
	String get_error() const { return last_error; }
	void stop();
	~FM3Cabin();
};
