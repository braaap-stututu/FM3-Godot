// The body of fm3_baked.gdshader / fm3_baked_cut.gdshader (2026-12-01: split so the cut-outs can have
// alpha-to-coverage, FM3_A2C, without the opaque world getting it)
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"

#include "res://viewer/fm3_baked_core.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D light_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec4 albedo_color = vec4(1.0);
uniform int show_alpha = 0;  // (debug, FM3_SHOW_ALPHA=1: the sampled alpha as grey, red = the UV's u, opaque)
// The light baked per vertex instead of a lightmap (*_nolm track shaders: the vertex colour; world_view.gd fm3_vlit)
uniform bool use_vlight = false;
// (an import's vertex light, 2026-12-17: the game drew texture x k x vertex colour; the viewer sets k / LightColor here so
// FM3's lerp(DarkColor, LightColor, light) gives the game's brightness (world_view.gd fm3_vlit_mod); FM3's own: 1)
uniform float vlight_scale = 1.0;
uniform bool use_vtint = false;  // (*_vert_1: the texture x a colour per vertex, 2026-12-12)

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 uv = fm3_baked_uv(UV, textureSize(albedo_tex, 0).y);
	vec4 a = texture(albedo_tex, uv, tex_bias) * albedo_color;
	a.rgb *= use_vtint ? COLOR.rgb : vec3(1.0);
	vec3 lm = use_vlight ? COLOR.rgb * vlight_scale : texture(light_tex, UV2, lm_bias).rgb;
	ALBEDO = fm3_baked_lit(a.rgb, lm, VERTEX);
	if (alpha_cut >= 0.0) {
		// (2026-11-30) Thin cut-outs (CrownJewel's pit canopy net and fences, alpha mean 35 / 255) vanished at a distance:
		// in the smaller mips their alpha averages below the cut: kept by scaling alpha with the mip level sampled.
		// (Alpha-to-coverage, as the game's alpha to mask: only in fm3_baked_cut.gdshader (FM3_A2C), which the viewer gives
		// the cut-out materials alone: Godot turns it on for the whole shader once ALPHA_ANTIALIASING_EDGE is written, and
		// in the shared shader the pit wall and stands went see-through, 2026-11-30)
		float lod = max(textureQueryLod(albedo_tex, uv).x, 0.0);
		ALPHA = a.a * (1.0 + lod * alpha_mip_k);
		if (tree_fade) {
			float tf_ = fm3_tree_factor(VERTEX, VIEW, NORMAL);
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
		DIFFUSE_LIGHT += fm3_baked_sun(ATTENUATION);
	}
}
