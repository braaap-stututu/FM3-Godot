// (2026-12-15) A view's culled commands, each class's eight distance bins one after another, nearest first, in one list with one count:
// the class is then one counted draw instead of eight (fm3_static.cpp _draw, FM3_STATIC_MERGE). One workgroup row a class.
layout(local_size_x = 64) in;
struct Command { uint index_count; uint instance_count; uint first_index; int vertex_offset; uint first_instance; };
layout(set = 0, binding = 1, std430) readonly buffer Tab { uvec2 tab[]; };          // a class's first command, its room a bin (0: blended)
layout(set = 0, binding = 2, std430) readonly buffer Src { Command src[]; };
layout(set = 0, binding = 3, std430) readonly buffer Counts { uint counts[]; };
layout(set = 0, binding = 4, std430) writeonly buffer Dst { Command dst[]; };
layout(set = 0, binding = 5, std430) writeonly buffer Totals { uint totals[]; };

void main() {
	uint c = gl_WorkGroupID.y;
	uint base = tab[c].x, room = tab[c].y;
	uint j = gl_GlobalInvocationID.x;
	if (room == 0u || j >= room * BINS) {
		return;
	}
	uint bin = j / room, n = j % room;
	uint pre = 0u;
	for (uint b = 0u; b < bin; b++) {
		pre += counts[c * BINS + b];
	}
	if (j == 0u) {
		uint t = 0u;
		for (uint b = 0u; b < BINS; b++) {
			t += counts[c * BINS + b];
		}
		totals[c] = t;
	}
	if (n < counts[c * BINS + bin]) {
		dst[base + pre + n] = src[base + bin * room + n];
	}
}
