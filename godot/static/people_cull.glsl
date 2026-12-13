// Which people a view sees, in which detail: their numbers into the list of their model and detail, the count into its command.
layout(local_size_x = 64) in;
struct Command { uint index_count; uint instance_count; uint first_index; int vertex_offset; uint first_instance; };
layout(set = 0, binding = 3, std430) buffer Commands { Command commands[]; };
layout(set = 0, binding = 4, std430) writeonly buffer Visible { uint visible[]; };

void main() {
	uint i = gl_GlobalInvocationID.x;
	if (i >= uint(P.k.z)) {
		return;
	}
	vec3 c = persons[i].place.xyz + vec3(0.0, 0.9, 0.0);
	const float r = 1.5;
	for (int p = 0; p < 6; p++) {
		if (dot(V.planes[p].xyz, c) - V.planes[p].w > r) {
			return;
		}
	}
	if (occluded(c, 1.1)) {
		return;
	}
	float px = 1.8 * V.viewport.z / max(distance(c, V.cam.xyz), 0.5);
	uint lod = P.lod.w > 0.5 ? 1u : (px >= P.lod.x ? 0u : (px >= P.lod.y ? 1u : (LODS < 4u || px >= P.lod.z ? 2u : (px >= P.k.x ? 3u : 4u))));
	bool cheer = false;
	for (int k = 0; k < int(V.car_k.x) && !cheer; k++) {
		vec2 q = (k & 1) == 0 ? V.cars[k >> 1].xy : V.cars[k >> 1].zw;
		cheer = distance(q, c.xz) < P.light.w;
	}
	uint cmd = persons[i].model * LODS + lod;
	uint n = atomicAdd(commands[cmd].instance_count, 1u);
	visible[commands[cmd].first_instance + n] = i | (cheer ? CHEER : 0u);
}
