// fm3_baked for merged meshes, one texture class per mesh (2026-12-05, TRACK-MERGE.md step 1, second form): every
// mesh merged here samples one albedo array and one lightmap array (its size classes), so the sampling is
// fm3_baked.gdshaderinc's own (texture with the bias, textureQueryLod), only with a layer: CUSTOM0 = (albedo layer,
// lightmap layer, alpha_cut, flags: 1 clamp_v, 2 tree_fade), CUSTOM1 = albedo_color, both half floats. (A first form
// picked the class per vertex in a 16-way switch: fewer meshes, but ~9 % slower on the GPU; removed.)
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"

uniform sampler2DArray albedo_arr : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray light_arr : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tex_bias = 0.0;
uniform float lm_bias = 0.0;
uniform vec3 ambient = vec3(0.14, 0.14, 0.18);
uniform vec3 sun = vec3(1.58, 1.57, 1.5);
uniform float gain = 1.0;
uniform float shadow_strength = 0.85;
uniform vec3 shadow_tint = vec3(-1.0);
uniform float alpha_mip_k = 0.25;
uniform float tree_fade_max = 20.0;
uniform float tree_cut = 0.25;

varying flat vec4 v_idx;
varying flat vec4 v_col;

void vertex() {
	v_idx = CUSTOM0;
	v_col = CUSTOM1;
}

vec3 to_linear(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

// (per merged mesh, as fm3_baked's uniforms: the merge groups by them; 2026-12-05, read per vertex they cost ~3 % of the
// GPU frame in the triple benchmark)
uniform float alpha_cut = -1.0;
uniform bool tree_fade = false;
uniform bool clamp_v = false;

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 uv = UV;
	if (clamp_v) {
		float hv = 0.5 / float(textureSize(albedo_arr, 0).y);
		uv.y = clamp(uv.y, hv, 1.0 - hv);
	}
	vec4 a = texture(albedo_arr, vec3(uv, v_idx.x), tex_bias) * v_col;
	vec3 lm = texture(light_arr, vec3(UV2, v_idx.y), lm_bias).rgb;
	ALBEDO = to_linear(fm3_fog(a.rgb * mix(ambient, sun, lm) * gain, VERTEX));
	if (alpha_cut >= 0.0) {
		float lod = max(textureQueryLod(albedo_arr, uv).x, 0.0);
		ALPHA = a.a * (1.0 + lod * alpha_mip_k);
		if (tree_fade) {
			vec3 fn = normalize(cross(dFdx(VERTEX), dFdy(VERTEX)));
			float k = 3.5151 * (abs(dot(fn, normalize(VIEW))) - 0.4226);
			float tf_ = clamp(k > 0.0 ? 1.2 * k * (1.0 + 0.0066 * length(VERTEX)) : 0.0, 0.0, tree_fade_max);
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
		DIFFUSE_LIGHT += shadow_tint.r >= 0.0 ? mix(shadow_tint, vec3(1.0), fm3_car_shadow(ATTENUATION)) : vec3(1.0 - shadow_strength + shadow_strength * fm3_car_shadow(ATTENUATION));
	}
}
