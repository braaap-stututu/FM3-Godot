// FM3's sky dome (SKY_DIFF_DESAT_1, its main pixel shader, disassembled 2026-12-02): in gamma space
//   colour = texture.rgb x (SkyScale.x + TimeGain.y x texture.a)
// with SkyScale.x = TrackSettings skyScale and TimeGain.y = skyGain (the captures' c222 / c249: MapleValley 1.25 / 1.2,
// AmalfiGP 1.2 / 0.11). Before: a StandardMaterial x skyScale on the linear colour, no skyGain (the GP's sky near the
// horizon a deeper, darker blue than the game's). Unlit; the viewer's exposure pass applies on top as everywhere.
shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled;

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform float sky_scale = 1.0;
uniform float sky_gain = 0.0;
uniform float test_k = 1.0;  // FM3_SKY_K: a test scale on top

vec3 to_linear(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void fragment() {
	// (the panels' edges: no repeat there, a hairline at every seam; half a texel of the mip it reads)
	vec2 h = 0.5 * exp2(ceil(max(textureQueryLod(albedo_tex, UV).x, 0.0))) / vec2(textureSize(albedo_tex, 0));
	vec4 t = texture(albedo_tex, clamp(UV, h, 1.0 - h));  // (no source_color: the sRGB values, the game's gamma-space numbers)
	ALBEDO = to_linear(t.rgb * (sky_scale + sky_gain * t.a) * test_k);
}
