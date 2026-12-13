// The body of fm3_glass.gdshader / fm3_glass_opac.gdshader (2026-12-02: split for the see-through windows)
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D light_tex : filter_linear_mipmap, repeat_enable, hint_default_white;
uniform sampler2D tex1 : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;  // the Diffuse texture (slot 2)
uniform bool has_diffuse = false;
uniform vec2 scale1 = vec2(1.0);
uniform samplerCube env_cube : filter_linear_mipmap;
uniform bool has_env = false;
uniform float base_keep = 0.0;  // where reflective: how much of the lit base remains
uniform float env_gain = 1.0;
uniform float body_level = 0.13;
uniform float refl_f0 = 0.15;  // (0.15 fits the captured office glass better than 0.25)
uniform float use_fresnel = 0.0;
uniform vec3 env_flip = vec3(1.0, 1.0, -1.0);  // (this scene's x is the game's mirrored)
uniform bool debug_env_only = false;
uniform int debug_part = 0;  // 1 lit base, 2 tinted environment, 3 reflection amount k (for fitting)
uniform vec3 env_fallback = vec3(0.45, 0.52, 0.56);
uniform bool has_lightmap = true;
uniform vec2 scale0 = vec2(1.0);
uniform vec3 tint0 = vec3(1.0);  // x: reflection amount (material parameter P[0].x)
uniform float cube_gain = 1.0;  // the static cube's own scale (envcube.json: its fetch constant's exponent, x2 on race tracks)
uniform float gain = 1.0;
uniform float glow = 0.0;  // (diff_spec_refl_glow_3: the diffuse x (1 + glow x its alpha))
uniform float opacity = 1.0;  // FM3_GLASS_OPAC: diff_spec_opac_refl_3's alpha floor P[1].z (alpha = mix(P1.z, 1, diffuse.a))  // the final multiplier (recipe 'gain': P[0].w in _3, P[2].z in _norm_4)
uniform vec3 tint1 = vec3(1.0);  // reflection tint (P[2].rgb: (0.5, 1, 1) on the office glass, its teal)
uniform vec3 ambient = vec3(0.14, 0.14, 0.18);  // FM3 PS c247
uniform vec3 sun = vec3(1.58, 1.57, 1.5);  // FM3 PS c248
uniform float unlit_level = 0.6;
// the sun's highlight (2026-12-13, fm3_spec.highlight2): strength x the mask's red, power, its slope, a strength whatever the mask
uniform vec4 hl = vec4(0.0);
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec4 road_gloss = vec4(10.0, 20.0, 0.5, 0.75);  // (.zw: the lightmap values the highlight fades between)
uniform vec3 shadow_tint = vec3(-1.0);  // (the track's ShadowColor, as fm3_baked; _apply_track_light)
uniform bool glass_shadow_raw = false;
uniform float shadow_strength = 0.85;  // (linear: FM3 darkens shadowed ground to ~0.42 of its gamma-space value, 0.42^2.2 = 0.15)

vec3 to_linear(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec4 t = texture(albedo_tex, UV * scale0);
	vec3 light = has_lightmap ? mix(ambient, sun, texture(light_tex, UV2).rgb) : vec3(unlit_level);
	float k = clamp(t.a * max(tint0.x, 0.75), 0.0, 1.0);  // (glass panes opaque-ish even where P[0].x is low)
	vec3 r = (INV_VIEW_MATRIX * vec4(reflect(-VIEW, NORMAL), 0.0)).xyz;
	// (this scene's x is the game's mirrored: the cube is looked up with x flipped)
	vec3 env = has_env ? texture(env_cube, r * env_flip).rgb : env_fallback;
	// Glass = a dark body (the unlit interior seen through it) plus a Fresnel reflection of the environment cube, both
	// tinted; fitted to the game's office windows in the captured frame (body 0.105 / 0.13 / 0.13 for tint (0.5, 1, 1)).
	float cosv = clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0);
	float schlick = refl_f0 + (1.0 - refl_f0) * pow(1.0 - cosv, 5.0);
	vec3 glass = body_level * mix(vec3(1.0), tint1, 0.4) + env * tint1 * schlick * env_gain;
	// (the colour: the Diffuse texture; albedo_tex is the SPEC mask, whose alpha k is; old scenes: the mask's rgb)
	vec4 dt_ = texture(tex1, UV * scale1);
	vec3 base = has_diffuse ? dt_.rgb * (1.0 + glow * dt_.a) : t.rgb;
	if (has_diffuse) {
		// the game's own combine (DIFF_SPEC_REFL_NORM_4.fxobj, disassembled): (diffuse + P[0].x * spec.a * cube) * P[2].z,
		// lit by the lightmap like every surface (the reflection is added, not blended: MapleValley's office front lost its
		// window frames under a fully reflective blend)
		vec3 c = (base + t.a * tint0.x * env * cube_gain) * gain * light;
		if (hl.x > 0.0 && has_lightmap) {
			float nh = dot(NORMAL, normalize(VIEW + normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz)));
			float gate = clamp((texture(light_tex, UV2).r - road_gloss.z) / max(road_gloss.w - road_gloss.z, 1e-4), 0.0, 1.0);
			c += nh > 0.0 ? (hl.w + hl.x * t.r) * gate * pow(min(nh, 1.0), max(hl.y + hl.z * t.r, 1.0)) : 0.0;
		}
		ALBEDO = to_linear(fm3_fog(c, VERTEX));
#ifdef FM3_GLASS_OPAC
		ALPHA = mix(opacity, 1.0, texture(tex1, UV * scale1).a);
#endif
	} else {
		ALBEDO = to_linear(fm3_fog(mix(base * light, glass, k), VERTEX));
	}
	if (debug_env_only) { ALBEDO = to_linear(env); }
	if (debug_part == 1) { ALBEDO = to_linear(base * light); }
	if (debug_part == 2) { ALBEDO = to_linear(env * tint1); }
	if (debug_part == 3) { ALBEDO = to_linear(vec3(k)); }
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		// (2026-12-04) the sun's shadow only near the cars, as fm3_baked / fm3_blend (fm3_carshadow.gdshaderinc): the game
		// shades its static world by the lightmaps alone. With the raw shadow map, New York's glass-fronted buildings sat
		// in the other buildings' shadow at 0.15 on top of their lightmap: 16 where the game reads 56 (68 without).
		// FM3_GLASS_SHADOW_RAW=1: as before (world_view.gd)
		float att = glass_shadow_raw ? ATTENUATION : fm3_car_shadow(ATTENUATION);
		DIFFUSE_LIGHT += shadow_tint.r >= 0.0 ? mix(shadow_tint, vec3(1.0), att) : vec3(1.0 - shadow_strength + shadow_strength * att);
	}
}
