// FM3Live (2026-12-05, the user: "cutting script cost"; "bigger engine reworks are fine"): the live viewer's per-frame
// hot paths in C++, compiled into our Godot build (custom_modules, frame-ir tools\libhost\build_libgodot.cmd). The
// viewer (world_view.gd) uses it when ClassDB has it and falls back to its GDScript otherwise (the official exe).
//
// First: placing the library cars' parts each frame (world_view.gd _update_live_cars; 0.65 ms of a 6.2 ms triple
// frame in GDScript): the parts are handed over once (set_parts, again when they change), then place() puts every
// visible one at move x offset (body) or wheel move x offset (wheel parts), with the wheel motion blur fade, exactly
// as the GDScript loop did.
#pragma once

#include "core/os/os.h"

#include "core/object/ref_counted.h"
#include "core/templates/hash_map.h"
#include "core/templates/local_vector.h"
#include "core/variant/dictionary.h"
#include "scene/resources/mesh.h"

class FM3Live : public RefCounted {
	GDCLASS(FM3Live, RefCounted);

	struct Part {
		ObjectID node;
		int64_t car = 0;
		Transform3D offset;
		int wk = -1; // wheel index, -1 = the body
		int blur = -1; // wheel blur kind: 0 = fades in with speed, 1 = fades out, else none
		int8_t fade_state = -1; // (place: the faded / visible / own shadow state last applied to the rendering server)
		bool direct = false; // a plain mesh (no children, not a mirror): its transform may go straight to the rendering server
	};
	bool direct_mode = false;

	// (the track's shade map, tools/fm3_shademap.py: shade_set)
	PackedByteArray shade_bin;
	HashMap<Vector2i, int> shade_tiles;
	int shade_tile = 32;
	LocalVector<Part> parts;
	// (2026-12-07) the viewer's merged car groups (world_view.gd _body_merge_*): their RenderingServer instances, placed
	// every frame at their car's move (wk -1) or their wheel's move
	struct Merged {
		int64_t car = 0;
		RID inst;
		int wk = -1;
	};
	LocalVector<Merged> merged;

protected:
	static void _bind_methods();

public:
	void shade_set(const PackedByteArray &p_bin, const PackedInt32Array &p_tiles, int p_tile);
	PackedByteArray shade_window(int p_x0, int p_z0, int p_n, float p_y) const;
	// (2026-12-15) Godot's own per-pass GPU / CPU timestamps (the editor's visual profiler): on / off, and the last frame's
	// [name, gpu ms, cpu ms] areas
	void profile_enable(bool p_on);
	Array profile();
	void set_parts(const Array &p_nodes, const PackedInt64Array &p_cars, const Array &p_offsets, const PackedInt32Array &p_wk,
			const PackedInt32Array &p_blur);
	int place(const Dictionary &p_moves, const Dictionary &p_wmoves, const Dictionary &p_speeds);
	// (2026-12-08) set_parts straight from world_view.gd's _car_parts ([node, car, offset, wheel, blur, cockpit, cast, gauge]):
	// the parts in a wheel skin or a merged body (their meta and no mesh) left out; returns the gauge parts (placed in
	// GDScript). The GDScript loop ran at every merge change.
	Array set_parts_from(const Array &p_car_parts);
	// (2026-12-08) big-endian 32-bit floats to host floats (the damage tables).
	PackedFloat32Array be_floats(const PackedByteArray &p_raw);
	// (2026-12-08) The damage directions matched to a mesh's vertices by position (world_view.gd _damage_parts_load):
	// p_sources = [[positions, directions] (PackedFloat32Array, xyz each), ...]; the first source wins a shared key, a
	// later vertex within one source wins; an exact key first, then its 26 neighbours. Returns [directions, missed].
	Array damage_match(const Array &p_sources, const PackedVector3Array &p_verts);
	// (2026-12-08) All of a car's parts in one call, each source's table built once: p_part_sources[i] = the source indices
	// of part i (PackedInt32Array, first wins), p_verts[i] its vertices. Returns [[directions, missed], ...].
	Array damage_match_all(const Array &p_sources, const Array &p_part_sources, const Array &p_verts);
	// (2026-12-08) world_view.gd _spin_wheels: each car's wheels turned by the distance it travelled (radius p_radius),
	// about each wheel's own axle at its hub (p_hubs: car -> 4 Vector3, the wheel meshes' centres at attach). The turn
	// state per car is kept here. Returns car -> its 4 spun wheel moves.
	Dictionary spin_wheels(const Dictionary &p_moves, const Dictionary &p_wmoves, const Dictionary &p_car_inv,
			const Dictionary &p_wheel_inv, const Dictionary &p_hubs, double p_radius);
	struct Spin {
		Vector3 prev;
		Vector3 axis;
		double angle = 0.0;
		bool has_prev = false;
		bool has_axis = false;
	};
	HashMap<int64_t, Spin> spin_state;
	// world_view.gd _sample(t): the game at time t (INF = the newest frame) from the streamed frames, step for step:
	// {cam, fov, moves, wmoves}.
	double extrap_ms() const {
		const String e = OS::get_singleton()->get_environment("FM3_LIVE_EXTRAP");
		return e.is_empty() ? 15.0 : e.to_float();
	}
	Dictionary sample(const Array &p_frames, double p_t, double p_car_lead, const Dictionary &p_car_inv, const Dictionary &p_wheel_inv,
			bool p_attached);
	int get_part_count() const { return (int)parts.size(); }
	void set_merged(const PackedInt64Array &p_cars, const Array &p_insts, const PackedInt32Array &p_wk);
	int place_merged(const Dictionary &p_moves, const Dictionary &p_wmoves);
	// (2026-12-08) world_view.gd _wheel_skin_arrays in C++: parts' surface arrays [arrays, offset, wheel] into one surface
	// (positions / normals / tangents through the offsets, colours / UV / UV2 / CUSTOM0 carried, indices offset and their
	// winding reversed for a mirrored offset; bones and weights for a skin). The GDScript took 60-80 ms a car.
	Array bake_arrays(const Array &p_items, bool p_skin);
	// (2026-12-08) world_view.gd _damage_step's per-vertex loop in C++: the damage table's lattice interpolated at each
	// prepared vertex (cell, fractions), the amount clamped, the vertex moved by its direction x amount. Returns
	// [positions, amounts (CUSTOM0), moved]. The GDScript loop was most of the damage job's 3 ms a frame.
	Array damage_deform(const PackedVector3Array &p_orig, const PackedInt32Array &p_vi, const PackedInt32Array &p_cell,
			const PackedVector3Array &p_fr, const PackedVector3Array &p_dv, const PackedFloat32Array &p_tab, double p_lo, double p_hi, bool p_any);
	// (2026-12-06) direct: place() hands the plain mesh parts' transforms straight to the RenderingServer instead of
	// set_global_transform (Godot's transform notifications cost ~0.24 ms a frame for ~270 parts live); their nodes'
	// own transforms then stay where they were attached. Mirrors and parts with children always go through the node.
	void set_direct(bool p_direct) { direct_mode = p_direct; }
	bool get_direct() const { return direct_mode; }
	// TRACK-MERGE.md step 1: the meshes' first surfaces in world space (their transforms) as one mesh: VERTEX, NORMAL, UV,
	// UV2, INDEX, and per mesh 8 floats of p_params as CUSTOM0 / CUSTOM1 (RGBA half) on all its vertices.
	Ref<ArrayMesh> merge(const Array &p_meshes, const Array &p_xforms, const PackedFloat32Array &p_params);
};
