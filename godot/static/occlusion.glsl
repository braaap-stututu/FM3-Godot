// Is a sphere wholly behind what this view drew in its last frame? (STATIC-WORLD.md "Occlusion") hiz0 / hiz1: the farthest
// depth of each 8 x 8 / 64 x 64 pixels then (depth is reversed: far is small). Placed as the last frame's camera saw it,
// grown by one hiz0 texel for what the camera's and the cars' motion uncovers within a frame.
layout(set = 0, binding = 8) uniform texture2D hiz0;
layout(set = 0, binding = 9) uniform texture2D hiz1;

bool occluded(vec3 centre, float r) {
	if (V.hiz.z < 0.5) {
		return false;
	}
	vec3 c = (V.prev_view * vec4(centre, 1.0)).xyz;
	float zn = -c.z - r, zf = -c.z + r;
	if (zn < 0.3) {
		return false;
	}
	vec2 lo = c.xy - r, hi = c.xy + r;
	vec4 x = vec4(lo.x / zn, lo.x / zf, hi.x / zn, hi.x / zf) * V.prev_proj.x - V.prev_proj.z;
	vec4 y = vec4(lo.y / zn, lo.y / zf, hi.y / zn, hi.y / zf) * V.prev_proj.y - V.prev_proj.w;
	vec2 a = vec2(min(min(x.x, x.y), min(x.z, x.w)), min(min(y.x, y.y), min(y.z, y.w)));
	vec2 b = vec2(max(max(x.x, x.y), max(x.z, x.w)), max(max(y.x, y.y), max(y.z, y.w)));
	if (any(greaterThan(a, vec2(1.0))) || any(lessThan(b, vec2(-1.0)))) {
		return false;   // (not on the last picture)
	}
	ivec2 size = ivec2(V.hiz.xy);
	ivec2 p = ivec2(floor((a * 0.5 + 0.5) * V.hiz.xy)) - int(V.hiz.w), q = ivec2(floor((b * 0.5 + 0.5) * V.hiz.xy)) + int(V.hiz.w);
	if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(q, size))) {
		return false;   // (partly outside it: what came in at the edge is unknown)
	}
	float d = (V.prev_z.x * -zn + V.prev_z.y) / zn;     // the sphere's nearest depth
	float far_ = 1.0;
	if (all(lessThan(q - p, ivec2(9)))) {
		for (int j = p.y; j <= q.y; j++) {
			for (int i = p.x; i <= q.x; i++) {
				far_ = min(far_, texelFetch(hiz0, ivec2(i, j), 0).r);
			}
		}
	} else {
		p >>= 3;
		q >>= 3;
		if (any(greaterThan(q - p, ivec2(7)))) {
			return false;
		}
		for (int j = p.y; j <= q.y; j++) {
			for (int i = p.x; i <= q.x; i++) {
				far_ = min(far_, texelFetch(hiz1, ivec2(i, j), 0).r);
			}
		}
	}
	return d < far_ * 0.999;
}
