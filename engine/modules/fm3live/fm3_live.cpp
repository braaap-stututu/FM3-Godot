// FM3Live: see fm3_live.h.
#include "fm3_live.h"

#include "core/math/math_funcs.h"
#include "core/object/class_db.h"
#include "scene/3d/node_3d.h"
#include "scene/3d/visual_instance_3d.h"

void FM3Live::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_parts", "nodes", "cars", "offsets", "wheel", "blur"), &FM3Live::set_parts);
	ClassDB::bind_method(D_METHOD("place", "moves", "wheel_moves", "speeds"), &FM3Live::place);
	ClassDB::bind_method(D_METHOD("get_part_count"), &FM3Live::get_part_count);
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
	for (const Part &p : parts) {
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
			}
		}
		if (p.wk >= 0 && wmove) {
			const Array wm = *wmove;
			if (p.wk < wm.size()) {
				n->set_global_transform(Transform3D(wm[p.wk]) * p.offset);
				placed++;
			}
		} else if (move) {
			n->set_global_transform(Transform3D(*move) * p.offset);
			placed++;
		}
	}
	return placed;
}
