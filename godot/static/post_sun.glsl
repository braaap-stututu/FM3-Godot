// The sun's glare (2026-12-13, STATIC-WORLD.md "The sun's glare"): how much of the sun's sphere this picture shows (the game: an
// occlusion query on SKY_Sun*), and in the main picture's pass the glare for all of them (sub_82AF4AA8):
//   area = the sphere's visible samples, as the game counts them, x 4 / pi x fov x (fov / 45)^2
//   glare += ((area - min^2) / (max^2 - min^2) x weight - glare) x decay
layout(local_size_x = 1, local_size_y = 1) in;
#ifdef DEPTH_MS
layout(set = 0, binding = 0) uniform sampler2DMS depth_tex;
#else
layout(set = 0, binding = 0) uniform sampler2D depth_tex;
#endif
layout(set = 0, binding = 1, std430) restrict buffer St { float glare; float n; float pad0, pad1; float share[8]; } st;
layout(set = 0, binding = 2, std140) uniform SunView {
	vec4 c, x, y, proj, uv0, uv1, sph, terms, misc, dep;
} V;

void main() {
	vec3 d = normalize(V.sph.xyz);
	vec3 r = normalize(cross(abs(d.y) < 0.99 ? vec3(0, 1, 0) : vec3(1, 0, 0), d));
	vec3 u = cross(d, r);
#ifdef DEPTH_MS
	ivec2 sz = textureSize(depth_tex);
	int ns = textureSamples(depth_tex);
#else
	ivec2 sz = textureSize(depth_tex, 0);
#endif
	int seen = 0, all = 0;
	for (int j = 0; j < 16; j++) {
		for (int i = 0; i < 16; i++) {
			vec2 o = (vec2(i, j) + 0.5) / 8.0 - 1.0;
			if (dot(o, o) > 1.0) {
				continue;
			}
			all++;
			vec3 p = V.sph.xyz + (r * o.x + u * o.y) * V.sph.w;
			if (p.z >= 0.0) {
				continue;
			}
			vec2 ndc = (V.proj.xy * p.xy + V.proj.zw * p.z) / -p.z;
			if (any(greaterThanEqual(abs(ndc), vec2(1.0)))) {
				continue; // (another screen's, or nobody's)
			}
			ivec2 q = ivec2((ndc * vec2(0.5, -0.5) + 0.5) * vec2(sz));
#ifdef DEPTH_MS
			float z = texelFetch(depth_tex, q, (i + j) % ns).r;
#else
			float z = texelFetch(depth_tex, q, 0).r;
#endif
			seen += int(z <= V.dep.x); // (reversed: the sky is the small end)
		}
	}
	int k = int(V.misc.w);
	st.n = P.pad;
	st.share[k] = float(seen) / float(max(all, 1));
	if (V.dep.y > 0.5) { // (the main picture: the other screens' shares are the last frame's)
		float s = 0.0;
		for (int i = 0; i < int(V.dep.z); i++) {
			s += st.share[i];
		}
		float g = max((min(s, 1.0) * V.terms.y - V.terms.z) / (V.terms.w - V.terms.z), 0.0) * V.terms.x;
		st.glare = mix(st.glare, g, V.misc.x);
		if (!(st.glare > 1e-4)) { // (also a NaN)
			st.glare = 0.0;
		}
	}
}
