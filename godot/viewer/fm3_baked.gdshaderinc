// The body of fm3_baked.gdshader / fm3_baked_cut.gdshader (2026-12-01: split so the cut-outs can have
// alpha-to-coverage, FM3_A2C, without the opaque world getting it)
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D light_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
// The game's texture LOD biases (2026-12-01, a MapleValley capture's fetch constants): the track's diffuse textures
// at -1.1875 (456 fetches, 27 shaders), its lightmaps at -0.75 (564), a few shaders' own sampler states (the road
// grain -1.375): every distant texture a mip or more sharper than Godot's default 0. world_view.gd sets them
uniform float tex_bias = 0.0;
uniform float lm_bias = 0.0;
uniform vec4 albedo_color = vec4(1.0);
uniform vec3 ambient = vec3(0.14, 0.14, 0.18);  // FM3 PS c247 (Ladera)
uniform vec3 sun = vec3(1.58, 1.57, 1.5);  // FM3 PS c248
uniform float gain = 1.0;
uniform float shadow_strength = 0.85;  // (linear: FM3 darkens shadowed ground to ~0.42 of its gamma-space value, 0.42^2.2 = 0.15)
// The shadowed light per channel (linear), when set: the track's ShadowColor (gamma) ^ 2.2 (world_view.gd
// _apply_track_light); shadow_tint.r < 0 = the single shadow_strength above.
uniform vec3 shadow_tint = vec3(-1.0);
uniform float alpha_cut = -1.0;  // >= 0: cut out below this alpha
uniform float alpha_mip_k = 0.25;  // (the cut-out's alpha x (1 + mip level x this): 0 = as before)
uniform int show_alpha = 0;  // (debug, FM3_SHOW_ALPHA=1: the sampled alpha as grey, red = the UV's u, opaque)
uniform bool tree_fade = false;  // (tree_* cards: the game's alpha factor by the card's angle to the view, fm3_track_export treefade)
uniform float tree_fade_max = 20.0;  // (the factor's cap: tests, FM3_TREEFADE_MAX)
uniform float tree_cut = 0.25;  // (the tree cards' cut-out threshold; the game tests alpha > 16 / 255 with alpha to mask: FM3_TREE_CUT)
// The light baked per vertex instead of a lightmap (*_nolm track shaders: the vertex colour; world_view.gd fm3_vlit)
uniform bool use_vlight = false;
uniform bool clamp_v = false;  // *_clampv_* shaders (2026-12-02): the game samples V clamped (Fujimi's mountain cards: wrapped, they drew
// translucent wedges of mountain into the sky)

vec3 to_linear(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 uv = UV;
	if (clamp_v) {
		float hv = 0.5 / float(textureSize(albedo_tex, 0).y);
		uv.y = clamp(uv.y, hv, 1.0 - hv);
	}
	vec4 a = texture(albedo_tex, uv, tex_bias) * albedo_color;
	vec3 lm = use_vlight ? COLOR.rgb : texture(light_tex, UV2, lm_bias).rgb;
	ALBEDO = to_linear(fm3_fog(a.rgb * mix(ambient, sun, lm) * gain, VERTEX));
	if (alpha_cut >= 0.0) {
		// (2026-11-30) Thin cut-outs (CrownJewel's pit canopy net and fences, alpha mean 35 / 255) vanished at a distance:
		// in the smaller mips their alpha averages below the cut: kept by scaling alpha with the mip level sampled.
		// (Alpha-to-coverage, as the game's alpha to mask: only in fm3_baked_cut.gdshader (FM3_A2C), which the viewer gives
		// the cut-out materials alone: Godot turns it on for the whole shader once ALPHA_ANTIALIASING_EDGE is written, and
		// in the shared shader the pit wall and stands went see-through, 2026-11-30)
		float lod = max(textureQueryLod(albedo_tex, uv).x, 0.0);
		ALPHA = a.a * (1.0 + lod * alpha_mip_k);
		if (tree_fade) {
			// tree_diff_opac_2_2sd's vertex shader: k = 3.5151 (|n.v| - cos 65 deg), alpha x 1.2 k (1 + 0.0066 d), d the
			// distance (0 edge-on; ~3 facing at 50 m); n its stored normal = the card's face normal (checked)
			vec3 fn = normalize(cross(dFdx(VERTEX), dFdy(VERTEX)));
			float k = 3.5151 * (abs(dot(fn, normalize(VIEW))) - 0.4226);
			float tf_ = clamp(k > 0.0 ? 1.2 * k * (1.0 + 0.0066 * length(VERTEX)) : 0.0, 0.0, tree_fade_max);
			ALPHA = a.a * tf_;
			if (show_alpha == 2) {  // (debug, FM3_SHOW_ALPHA=2: red = the factor / 4, green = the texture's alpha, blue = the result)
				ALBEDO = vec3(0.0);
				EMISSION = vec3(tf_ / 4.0, a.a, clamp(ALPHA, 0.0, 1.0));
				ALPHA = 1.0;
			}
			ALPHA_SCISSOR_THRESHOLD = tree_cut;
#ifdef FM3_A2C
			ALPHA_ANTIALIASING_EDGE = tree_cut;
#endif
		}
		if (show_alpha == 1) {
			ALBEDO = vec3(0.0);
			EMISSION = vec3(fract(uv.x), a.a, fract(uv.y));  // (unlit: the picture holds them sRGB-encoded)
			ALPHA = 1.0;
		}
		ALPHA_SCISSOR_THRESHOLD = alpha_cut;
#ifdef FM3_A2C
		ALPHA_ANTIALIASING_EDGE = alpha_cut;
		ALPHA_TEXTURE_COORDINATE = uv * vec2(textureSize(albedo_tex, 0));
#endif
	}
}

void light() {
	// Final = ALBEDO * DIFFUSE_LIGHT (no ambient): the baked colour where the sun reaches, darker by shadow_strength
	// where a dynamic object shadows it. (Only the sun is a light in the viewer.)
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT += shadow_tint.r >= 0.0 ? mix(shadow_tint, vec3(1.0), fm3_car_shadow(ATTENUATION)) : vec3(1.0 - shadow_strength + shadow_strength * fm3_car_shadow(ATTENUATION));
	}
}
