// One view's visible chunks as indexed indirect draw commands, per class (STATIC-WORLD.md 3).
layout(local_size_x = 64) in;
layout(set = 0, binding = 1, std430) readonly buffer Chunks { Chunk chunks[]; };
layout(set = 0, binding = 2, std430) readonly buffer Hidden { uint hidden_bits[]; };
struct Command { uint index_count; uint instance_count; uint first_index; int vertex_offset; uint first_instance; };
layout(set = 0, binding = 3, std430) writeonly buffer Commands { Command commands[]; };
layout(set = 0, binding = 4, std430) buffer Counts { uint counts[]; };

void main() {
#ifdef NO_DRAW
	return;                 // (test: nothing of the static world)
#endif
	uint i = gl_GlobalInvocationID.x;
	if (i >= V.cull.x) {
		return;
	}
	Chunk c = chunks[i];
	if ((c.layers & CHUNK_SKY) != 0u) {
		c.sphere.xyz += V.cam.xyz + vec3(0.0, V.shadow_tint.w, 0.0);
	}
	bool seen = (c.layers & V.cull.y) != 0u && (hidden_bits[c.node >> 5u] & (1u << (c.node & 31u))) == 0u;
	for (int p = 0; p < 6 && seen; p++) {
		seen = dot(V.planes[p].xyz, c.sphere.xyz) - V.planes[p].w <= c.sphere.w;
	}
	if (seen && (c.layers & CHUNK_SKY) == 0u && occluded(c.sphere.xyz, c.sphere.w)) {
		seen = false;
		atomicAdd(counts[V.cull.z * BINS], 1u);     // (the statistics: after the classes' counts)
	}
	if (c.room == 0u) {     // (blended: drawn in the order they were added, so each has its own slot)
		commands[c.base] = Command(c.index_count, seen ? 1u : 0u, c.first_index, 0, i);
		return;
	}
	if (!seen) {
		return;
	}
	// the bin by the distance to the chunk's near side: below 8 m, 16, 32, ... (near to far drawing: less drawn over)
	float d = max(distance(V.cam.xyz, c.sphere.xyz) - c.sphere.w, 1.0);
	uint bin = uint(clamp(floor(log2(d)) - 2.0, 0.0, float(BINS - 1)));
	uint n = atomicAdd(counts[c.cls * BINS + bin], 1u);
	commands[c.base + bin * c.room + n] = Command(c.index_count, 1u, c.first_index, 0, i);
}
