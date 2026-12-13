// The final pass (ps 5b7efac9b0c87a00): desat(scene + bloom) through the tone curve, then the console's display table
// (both as fm3_exposure.gdshader). The output is the 8-bit picture's own gamma values.
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 frag;
layout(set = 0, binding = 0) uniform sampler2D scene;
layout(set = 0, binding = 1) uniform sampler2D bloom_tex;
const float TOE[17] = float[](0.0, 6.0, 16.0, 32.0, 48.0, 65.0, 81.0, 98.0, 115.0, 132.0, 150.0, 167.0, 185.0, 202.0, 220.0, 238.0, 255.0);

float toe(float v) {
	v = clamp(v, 0.0, 1.0);
	float x = v * 255.0 / 16.0;
	int i = min(int(x), 15);
	float x0 = float(i) * 16.0, x1 = i == 15 ? 255.0 : x0 + 16.0;
	return mix(TOE[i], TOE[i + 1], clamp((v * 255.0 - x0) / (x1 - x0), 0.0, 1.0)) / 255.0;
}

void main() {
	vec3 s = min(enc(textureLod(scene, uv, 0.0).rgb) + sun_glow(uv), vec3(4.0));
	if (P.toe > 1.5) { // (FM3_POST_VIEW: what live_track.ps1 -Probe reads from the game)
		frag = vec4(P.toe > 2.5 ? textureLod(bloom_tex, uv, 0.0).rgb : s * 0.25, 1.0);
		return;
	}
	if (P.bloom > 0.0) {
		s += textureLod(bloom_tex, uv, 0.0).rgb;
	}
	float y = dot(s, P.luma.rgb);
	vec3 c = mix(vec3(y), s, P.desat) * P.tint.rgb * tone_gain(y) + P.boost;
	if (P.toe > 0.0) {
		c = vec3(toe(c.r), toe(c.g), toe(c.b));
	}
	frag = vec4(c, 1.0);
}
