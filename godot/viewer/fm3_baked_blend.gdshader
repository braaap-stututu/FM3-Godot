// fm3_baked.gdshader with alpha blending (grass decal cards). FM3's static world, lit as the game lights it: albedo x lerp(ambient c247, sun c248, colour lightmap), computed on
// the raw (gamma-space) texture values as the Xbox 360 does, then converted to linear for Godot (with the linear tone
// mapper the screen gets exactly that value). Godot's own lighting adds nothing (no N.L, no ambient): the sun only
// takes light away where a dynamic object (car, person) shadows the surface, as FM3's shadow map does over its baked world.
shader_type spatial;
render_mode cull_disabled, depth_draw_never, ambient_light_disabled, specular_disabled, diffuse_lambert;
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"

#include "res://viewer/fm3_baked_core.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D light_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec4 albedo_color = vec4(1.0);

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec4 a = texture(albedo_tex, UV, tex_bias) * albedo_color;
	vec3 lm = texture(light_tex, UV2, lm_bias).rgb;
	ALBEDO = fm3_baked_lit(a.rgb, lm, VERTEX);
	ALPHA = a.a;
}

void light() {
	// Final = ALBEDO * DIFFUSE_LIGHT (no ambient): the baked colour where the sun reaches, darker by shadow_strength
	// where a dynamic object shadows it. (Only the sun is a light in the viewer.)
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT += fm3_baked_sun(ATTENUATION);
	}
}
