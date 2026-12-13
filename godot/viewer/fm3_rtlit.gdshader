// The game's surfaces lit at run time (diff_1_nolm, diff_1_2sd_nolm, diff_spec_1_nolm, ...: the loose track objects: cones,
// markers, barriers; disassembled 2026-12-13, constants from a Fujimi capture): in gamma space
//   colour = (texture x (ambColor + saturate(n.l) x sunColor) + saturate(n.h)^P[0].w x texture.r x P[0].z) x lerp(shad_color, 1,
//   the cars' shadow map)   (the highlight: the main view's variant, the one with TimeGain)
// ambColor c221 = TrackSettings LightAmbient, sunColor c251 = 1, shad_color c240 = ShadowColor, sunDir c250 = the shadow light's
// direction. No shade of the track: a cone under a tree is as bright as one in the sun, as in the game.
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled, diffuse_lambert;
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"
#include "res://viewer/fm3_baked_core.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec3 light_ambient = vec3(0.5, 0.5, 0.57);
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);  // (towards the sun, world)
uniform float out_max = 1.0;  // (as fm3_blend: above 1 when the final pass reads the linear picture)
uniform vec2 spec = vec2(0.0, 1.0);  // (the material's P[0].zw: the highlight's strength and power)
varying vec3 wnormal;

void vertex() {
	// (the stored normal: Godot turns NORMAL round on back faces when nothing is culled, the game does not)
	wnormal = MODEL_NORMAL_MATRIX * NORMAL;
}

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec4 a = texture(albedo_tex, UV, tex_bias);
	vec3 n = normalize(wnormal);
	vec3 l = light_ambient + vec3(clamp(dot(n, sun_dir), 0.0, 1.0));
	vec3 h = normalize(normalize(CAMERA_POSITION_WORLD - fm3_wpos) + sun_dir);
	float s = spec.x > 0.0 ? pow(clamp(dot(n, h), 0.0, 1.0), spec.y) * a.r * spec.x : 0.0;
	vec3 c = clamp(fm3_fog((a.rgb * l + s) * gain, VERTEX), 0.0, out_max);
	ALBEDO = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
	if (alpha_cut >= 0.0) {
		ALPHA = a.a;
		ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	}
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT += fm3_baked_sun(ATTENUATION);
	}
}
