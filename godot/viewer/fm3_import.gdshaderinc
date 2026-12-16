// The body of fm3_import.gdshader / fm3_import_cut.gdshader (2026-12-16): an imported track (another game's, with no FM3
// lightmap) lit by FM3's own lightmap formula, the lightmap made up per pixel from what an FM3 lightmap holds:
//   colour = albedo x lerp(DarkColor c247, LightColor c248, sky x ao + n.l x sun visibility)   (gamma space)
// FM3's baked light (Silverstone's lightmaps: the sunlit road ~0.70 = LightAmbient 0.25 + the sun's n.l 0.45 at 27 deg;
// the shade ~ LightAmbient) is the sky's share (TrackSettings LightAmbient) plus the sun's cosine where the sun reaches.
// Here the sun's reach is Godot's shadow map (the import's own buildings cast, world_view.gd _import_look) and the sky's
// occlusion an optional bake per vertex (COLOR_0.r, use_ao). Fog as the baked world's.
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"
#include "res://viewer/fm3_baked_core.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec4 albedo_color = vec4(1.0);
uniform vec3 sky = vec3(0.3);  // TrackSettings LightAmbient: the lightmap level of the shade
uniform bool use_ao = false;  // COLOR_0.r = the sky's visibility (a bake: tools/import_ao.py)
// (how much of the bake: 1 - ao_k (1 - ao). At 1 the backs of signs and gantries in the sun's shadow went black (sky x ao
// alone, ao ~0.1-0.3); FM3's own lightmaps keep some light there (bounce): 0.6 keeps 40 % of the sky everywhere)
uniform float ao_k = 0.6;
uniform bool use_vcol = false;  // COLOR_0.rgb tints the albedo (the glTF material's vertex colours)
// Foliage (extras fm3_foliage, tools/import_env.py: green cut-outs): lit as FM3's tree cards, whose lightmap holds the
// light of the ground they stand in, not the card's own facing (per-card n.l turned cards facing away dark and those
// facing the sun into bright streaks): the ground's n.l with a little of the card's, and the game's alpha by the card's
// angle to the view (fm3_tree_factor, the tree_* cards' fade: edge-on cards thin out instead of showing as lines).
uniform bool foliage = false;
uniform float foliage_own = 0.3;  // (the card's own |n.l| share)
uniform float foliage_fade_min = 0.5;  // (the fade's floor: PGR's trees are many cards, not FM3's crossed pairs; at 0 they thinned out)
varying vec3 alb;
varying vec3 up_v;
varying float ao;
varying float fog_f;

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec4 t = texture(albedo_tex, UV, tex_bias) * albedo_color;
	alb = t.rgb * (use_vcol ? COLOR.rgb : vec3(1.0));
	ao = use_ao ? 1.0 - ao_k * (1.0 - COLOR.r) : 1.0;
	fog_f = clamp(length(VERTEX) * fm3_fog_k.x + fm3_fog_k.y, 0.0, fm3_fog_k.z) * fm3_fog_k.w;
	up_v = (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz;
	ALBEDO = vec3(1.0);
#ifdef FM3_CUT
	float lod = max(textureQueryLod(albedo_tex, UV).x, 0.0);
	ALPHA = t.a * (1.0 + lod * alpha_mip_k);
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	if (foliage) {
		ALPHA = t.a * max(fm3_tree_factor(VERTEX, VIEW, NORMAL), foliage_fade_min);
		ALPHA_SCISSOR_THRESHOLD = tree_cut;
	}
#ifdef FM3_A2C
	ALPHA_ANTIALIASING_EDGE = foliage ? tree_cut : alpha_cut;
	ALPHA_TEXTURE_COORDINATE = UV * vec2(textureSize(albedo_tex, 0));
#endif
#endif
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		float ndl = foliage ? mix(max(dot(normalize(up_v), LIGHT), 0.0), abs(dot(NORMAL, LIGHT)), foliage_own)
			: max(dot(NORMAL, LIGHT), 0.0);
		// (FM3's lightmaps are 8-bit: the made-up one stops at 1, as theirs do: Amalfi's and Suzuka's p90-p99 sit at 1.00)
		vec3 lm = min(sky * ao + vec3(ndl * fm3_car_shadow(ATTENUATION)), vec3(1.0));
		vec3 c = alb * mix(ambient, sun, lm) * gain;
		DIFFUSE_LIGHT += to_linear(mix(c, fm3_fog_color, fog_f));
	}
}
