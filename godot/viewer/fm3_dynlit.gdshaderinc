// The body of fm3_dynlit.gdshader / fm3_dynlit_cut.gdshader (2026-12-02: split for the sun-lit cut-outs)
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec4 albedo_color = vec4(1.0);
uniform bool use_vcol = false;
uniform float alpha_cut = -1.0;
uniform float alpha_mip_k = 0.25;  // (as fm3_baked: the cut-out's alpha x (1 + mip level x this))
uniform float tex_bias = 0.0;  // (cut-outs: the game's track bias -1.1875, _cutout_tests)
uniform vec3 ambient = vec3(0.14, 0.14, 0.18);
uniform vec3 sun = vec3(1.58, 1.57, 1.5);
uniform vec3 shade = vec3(0.32, 0.37, 0.45);
uniform float gain = 1.0;
varying vec3 alb;

vec3 to_linear(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

vec3 to_gamma(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
}

void fragment() {
	vec4 t = texture(albedo_tex, UV, tex_bias);
#ifdef FM3_CUT
	// (2026-12-02) the sun-lit cut-outs as the baked ones (fm3_baked.gdshaderinc): alpha kept down the mips, the game's
	// bias, alpha-to-coverage (FM3_A2C) under MSAA. Before: a plain discard, and the GP's chain-link fences (chainlink1,
	// no lightmap) faded out a few metres away where the game's stay a visible mesh
	float lod = max(textureQueryLod(albedo_tex, UV).x, 0.0);
	ALPHA = t.a * albedo_color.a * (1.0 + lod * alpha_mip_k);
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
#ifdef FM3_A2C
	ALPHA_ANTIALIASING_EDGE = alpha_cut;
	ALPHA_TEXTURE_COORDINATE = UV * vec2(textureSize(albedo_tex, 0));
#endif
#else
	if (alpha_cut >= 0.0 && t.a * albedo_color.a < alpha_cut) {
		discard;
	}
#endif
	// (the glTF texture is sRGB: source_color gives linear; the game works on the gamma values)
	alb = to_gamma(t.rgb) * albedo_color.rgb;
	if (use_vcol) {
		alb *= COLOR.rgb;
	}
	ALBEDO = vec3(1.0);
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		float ndl = max(dot(NORMAL, LIGHT), 0.0);
		vec3 vis = mix(shade, vec3(1.0), ATTENUATION);
		DIFFUSE_LIGHT += to_linear(alb * (ambient + (sun - ambient) * ndl * vis) * gain);
	}
}
