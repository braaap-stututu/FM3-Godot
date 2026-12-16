// fm3_baked for merged meshes, one texture class per mesh (2026-12-05, TRACK-MERGE.md step 1, second form): every
// mesh merged here samples one albedo array and one lightmap array (its size classes), so the sampling is
// fm3_baked.gdshaderinc's own (texture with the bias, textureQueryLod), only with a layer: CUSTOM0 = (albedo layer,
// lightmap layer, alpha_cut, flags: 1 clamp_v, 2 tree_fade), CUSTOM1 = albedo_color, both half floats. (A first form
// picked the class per vertex in a 16-way switch: fewer meshes, but ~9 % slower on the GPU; removed.)
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"

#include "res://viewer/fm3_baked_core.gdshaderinc"

uniform sampler2DArray albedo_arr : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray light_arr : filter_linear_mipmap_anisotropic, repeat_enable;

varying flat vec4 v_idx;
varying flat vec4 v_col;

void vertex() {
	v_idx = CUSTOM0;
	v_col = CUSTOM1;
}

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 uv = fm3_baked_uv(UV, textureSize(albedo_arr, 0).y);
	vec4 a = texture(albedo_arr, vec3(uv, v_idx.x), tex_bias) * v_col;
	vec3 lm = texture(light_arr, vec3(UV2, v_idx.y), lm_bias).rgb;
	ALBEDO = fm3_baked_lit(a.rgb, lm, VERTEX);
	if (alpha_cut >= 0.0) {
		float lod = max(textureQueryLod(albedo_arr, uv).x, 0.0);
		ALPHA = a.a * (1.0 + lod * alpha_mip_k);
		if (tree_fade) {
			float tf_ = fm3_tree_factor(VERTEX, VIEW, NORMAL);
			ALPHA = a.a * tf_;
		}
		ALPHA_SCISSOR_THRESHOLD = alpha_cut;
#ifdef FM3_A2C
		ALPHA_ANTIALIASING_EDGE = alpha_cut;
		ALPHA_TEXTURE_COORDINATE = uv * vec2(textureSize(albedo_arr, 0).xy);
#endif
	}
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT += fm3_baked_sun(ATTENUATION);
	}
}
