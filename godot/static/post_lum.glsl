// The scene's mean luminance (the game's passes 98c51b1e094205eb and 4a17014edfabf5f0, without the adaptation: that is
// the viewer's, by time), from the bright pass's alpha
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D level0;
layout(set = 0, binding = 1, std430) restrict writeonly buffer Out { vec4 mean; } O_;
shared float part[64];

void main() {
	float s = 0.0;
	for (int y = 0; y < 4; y++) {
		for (int x = 0; x < 4; x++) { // (32 x 32 taps over the picture)
			s += textureLod(level0, (vec2(gl_LocalInvocationID.xy * 4u) + vec2(x, y) + 0.5) / 32.0, 0.0).a;
		}
	}
	part[gl_LocalInvocationIndex] = s;
	memoryBarrierShared();
	barrier();
	if (gl_LocalInvocationIndex == 0u) {
		float t = 0.0;
		for (int i = 0; i < 64; i++) {
			t += part[i];
		}
		O_.mean = vec4(t / 1024.0);
	}
}
