// The occluder chunks in view -> their draws (one list for the one-sided, one for the two-sided).
layout(local_size_x = 64) in;
layout(set = 0, binding = 1, std430) readonly buffer Chunks { Chunk chunks[]; };
layout(set = 0, binding = 2, std430) readonly buffer Hidden { uint hidden_bits[]; };
struct Command { uint index_count; uint instance_count; uint first_index; int vertex_offset; uint first_instance; };
layout(set = 0, binding = 3, std430) writeonly buffer Commands { Command commands[]; };
layout(set = 0, binding = 4, std430) buffer Counts { uint counts[]; };

void main() {
	uint i = gl_GlobalInvocationID.x;
	if (i >= chunks.length()) {
		return;
	}
	Chunk c = chunks[i];
	if ((c.layers & V.cull.y) == 0u || (hidden_bits[c.node >> 5u] & (1u << (c.node & 31u))) != 0u) {
		return;
	}
	for (int p = 0; p < 6; p++) {
		if (dot(V.planes[p].xyz, c.sphere.xyz) - V.planes[p].w > c.sphere.w) {
			return;
		}
	}
	uint n = atomicAdd(counts[c.cls], 1u);
	commands[c.base + n] = Command(c.index_count, 1u, c.first_index, 0, 0u);
}
