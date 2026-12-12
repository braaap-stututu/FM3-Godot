// The occluders' small depth -> hiz0 (LEVEL 0: the farthest of each 3 x 3) -> hiz1 (LEVEL 1: of each 8 x 8): occlusion.glsl.
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform texture2D src;
layout(set = 0, binding = 1, r32f) uniform writeonly image2D dst;

void main() {
	ivec2 o = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(o, imageSize(dst)))) {
		return;
	}
	ivec2 last = textureSize(src, 0) - 1;
	float f = 1.0;
#if LEVEL == 0
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			f = min(f, texelFetch(src, clamp(o + ivec2(i, j), ivec2(0), last), 0).r);
		}
	}
#else
	for (int j = 0; j < 8; j++) {
		for (int i = 0; i < 8; i++) {
			f = min(f, texelFetch(src, min(o * 8 + ivec2(i, j), last), 0).r);
		}
	}
#endif
	imageStore(dst, o, vec4(f));
}
