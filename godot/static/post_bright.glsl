// The scene averaged down (ps c244a21ac3a9be63) and the bright pass (ps 58dc46c8b0b963ea) in one:
//   max(scene * tone + boost + last bloom * 60 * bloomPersist - 1/255 - bloomCutoff, 0) * bloomScale
// alpha: the scene's luminance, for post_lum
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D scene;
layout(set = 0, binding = 1) uniform sampler2D last_bloom;
layout(set = 0, binding = 2, rgba16f) uniform restrict writeonly image2D dst;

void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(p, ivec2(P.size)))) {
		return;
	}
	vec3 s = vec3(0.0);
	for (int y = 0; y < 4; y++) { // (4 x 4 bilinear taps: every texel of up to 8 x 8 a pixel)
		for (int x = 0; x < 4; x++) {
			s += enc(textureLod(scene, (vec2(p) + (vec2(x, y) + 0.5) * 0.25) / P.size, 0.0).rgb);
		}
	}
	s = min(s / 16.0 + sun_glow((vec2(p) + 0.5) / P.size), vec3(4.0));
	float l = dot(s, LUMA);
	vec3 c = s * tone_gain(l) + P.boost + textureLod(last_bloom, (vec2(p) + 0.5) / P.size, 0.0).rgb * P.persist - 1.0 / 255.0 - P.cutoff;
	imageStore(dst, p, vec4(min(max(c, vec3(0.0)) * P.scale, vec3(4.0)), l));
}
