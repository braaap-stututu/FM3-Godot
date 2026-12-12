// The game's final pass and bloom (2026-12-12; FM3Post, engine/modules/fm3live). Its scene is in gamma units (our linear
// colour through the sRGB curve, extended above 1) and stops at 4 (2_10_10_10 with an exponent of 2).
layout(push_constant, std430) uniform PC {
	float white, black, gamma_inv, boost;
	float desat, s_scale, persist, cutoff;
	float scale, toe, bloom, pad;
	vec2 size, src;
	vec4 tint, luma; // (TrackSettings DesatPostMod and DesatLuminosity)
} P;

vec3 enc(vec3 x) {
	x = max(x, vec3(0.0));
	return min(mix(x * 12.92, 1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, x)) * P.s_scale, vec3(4.0));
}

// (vertex shaders 2a342f670b5bb28a / f1a9eb4ba8138c24 make the curve's terms: white, black, 1/gamma, boost)
float tone_gain(float y) {
	float yp = y * 0.9874;
	float wb = max(P.white - P.black, 1e-4);
	float x = max((yp - P.black) / wb, max((0.1 - P.black) / wb, 0.0));
	return pow(max(x, 1e-6), P.gamma_inv) / max(yp, 0.1);
}
const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);
