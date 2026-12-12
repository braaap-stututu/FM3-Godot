// The farthest depth of every 8 x 8 pixels (LEVEL 0, from the 4x MSAA depth, one sample a pixel in a fixed pattern) and of every
// 8 x 8 of those (LEVEL 1): occlusion.glsl.
layout(local_size_x = 8, local_size_y = 8) in;
#if LEVEL == 0
layout(set = 0, binding = 0) uniform texture2DMS src;
#else
layout(set = 0, binding = 0) uniform texture2D src;
#endif
layout(set = 0, binding = 1, r32f) uniform writeonly image2D dst;

void main() {
	ivec2 o = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(o, imageSize(dst)))) {
		return;
	}
#if LEVEL == 0
	ivec2 size = textureSize(src) - 1;
#else
	ivec2 size = textureSize(src, 0) - 1;
#endif
	float f = 1.0;
	for (int j = 0; j < 8; j++) {
		for (int i = 0; i < 8; i++) {
			ivec2 p = min(o * 8 + ivec2(i, j), size);
#if LEVEL == 0
			f = min(f, texelFetch(src, p, (i + 2 * j) & 3).r);
#else
			f = min(f, texelFetch(src, p, 0).r);
#endif
		}
	}
	imageStore(dst, o, vec4(f));
}
