// Is a sphere wholly behind the world's large surfaces? (STATIC-WORLD.md "Occlusion") hiz0: this frame's depth of those surfaces
// (occluders: big solid triangles) drawn small, 1/8 of the view a side, each texel the farthest of its 3 x 3 (so an edge
// never hides too much); hiz1: the farthest of each 8 x 8 of them. Depth is reversed: far is small.
layout(set = 0, binding = 8) uniform texture2D hiz0;
layout(set = 0, binding = 9) uniform texture2D hiz1;

bool occluded(vec3 centre, float r) {
	if (V.hiz.z < 0.5) {
		return false;
	}
	vec3 c = (V.view * vec4(centre, 1.0)).xyz;
	float zn = -c.z - r, zf = -c.z + r;
	if (zn < 0.3) {
		return false;
	}
	vec2 lo = c.xy - r, hi = c.xy + r;
	vec4 x = vec4(lo.x / zn, lo.x / zf, hi.x / zn, hi.x / zf) * V.projection[0][0] - V.projection[2][0];
	vec4 y = vec4(lo.y / zn, lo.y / zf, hi.y / zn, hi.y / zf) * V.projection[1][1] - V.projection[2][1];
	vec2 a = vec2(min(min(x.x, x.y), min(x.z, x.w)), min(min(y.x, y.y), min(y.z, y.w)));
	vec2 b = vec2(max(max(x.x, x.y), max(x.z, x.w)), max(max(y.x, y.y), max(y.z, y.w)));
	ivec2 last = ivec2(V.hiz.xy) - 1;
	ivec2 p = clamp(ivec2(floor((a * 0.5 + 0.5) * V.hiz.xy)), ivec2(0), last);
	ivec2 q = clamp(ivec2(floor((b * 0.5 + 0.5) * V.hiz.xy)), ivec2(0), last);
	float d = (V.projection[2][2] * -zn + V.projection[3][2]) / zn;     // the sphere's nearest depth
	if (all(lessThan(q - p, ivec2(5)))) {
		for (int j = p.y; j <= q.y; j++) {
			for (int i = p.x; i <= q.x; i++) {
				if (texelFetch(hiz0, ivec2(i, j), 0).r <= d) {
					return false;
				}
			}
		}
		return true;
	}
	p >>= 3;
	q >>= 3;
	if (any(greaterThan(q - p, ivec2(9)))) {
		return false;
	}
	for (int j = p.y; j <= q.y; j++) {
		for (int i = p.x; i <= q.x; i++) {
			if (texelFetch(hiz1, ivec2(i, j), 0).r <= d) {
				return false;
			}
		}
	}
	return true;
}
