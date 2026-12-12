// One level of the blur: down by 2 with the game's 7-tap kernel (ps c8e364190753a770 down the picture, then
// b9c3764fc70c9819 across) as one pass
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D src_tex;
layout(set = 0, binding = 1, rgba16f) uniform restrict writeonly image2D dst;
const float W[7] = float[](0.118676, 0.142604, 0.157924, 0.161592, 0.157924, 0.142604, 0.118676);
const float O[7] = float[](-5.5, -3.5, -1.5, 0.0, 1.5, 3.5, 5.5);

void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(p, ivec2(P.size)))) {
		return;
	}
	vec2 uv = (vec2(p) + 0.5) / P.size;
	vec2 t = vec2(1.0 / P.size.x, 1.0 / vec2(textureSize(src_tex, 0)).y); // (across: in texels of the half-wide picture)
	vec3 c = vec3(0.0);
	for (int y = 0; y < 7; y++) {
		for (int x = 0; x < 7; x++) {
			c += textureLod(src_tex, uv + vec2(O[x], O[y]) * t, 0.0).rgb * (W[x] * W[y]);
		}
	}
	imageStore(dst, p, vec4(c, 0.0));
}
