// The math fm3_baked (one texture per material) and fm3_baked_array1 (the merged meshes, texture arrays) share
// (2026-12-06: before, the array shader was a copy of fm3_baked's, and the two had already drifted). Included after
// fm3_fog / fm3_carshadow; each shader declares its own samplers and calls these in the same order as before, so the
// pictures are unchanged.

// The game's texture LOD biases (2026-12-01, a MapleValley capture's fetch constants): the track's diffuse textures
// at -1.1875 (456 fetches, 27 shaders), its lightmaps at -0.75 (564), a few shaders' own sampler states (the road
// grain -1.375): every distant texture a mip or more sharper than Godot's default 0. world_view.gd sets them
uniform float tex_bias = 0.0;
uniform float lm_bias = 0.0;
uniform vec3 ambient = vec3(0.14, 0.14, 0.18);  // FM3 PS c247 (Ladera)
uniform vec3 sun = vec3(1.58, 1.57, 1.5);  // FM3 PS c248
uniform float gain = 1.0;
uniform float shadow_strength = 0.85;  // (linear: FM3 darkens shadowed ground to ~0.42 of its gamma-space value, 0.42^2.2 = 0.15)
// The shadowed light per channel (linear), when set: the track's ShadowColor (gamma) ^ 2.2 (world_view.gd
// _apply_track_light); shadow_tint.r < 0 = the single shadow_strength above.
uniform vec3 shadow_tint = vec3(-1.0);
uniform float alpha_cut = -1.0;  // >= 0: cut out below this alpha
uniform float alpha_mip_k = 0.25;  // (the cut-out's alpha x (1 + mip level x this): 0 = as before)
uniform bool tree_fade = false;  // (tree_* cards: the game's alpha factor by the card's angle to the view, fm3_track_export treefade)
uniform float tree_fade_max = 20.0;  // (the factor's cap: tests, FM3_TREEFADE_MAX)
uniform float tree_cut = 0.25;  // (the tree cards' cut-out threshold; the game tests alpha > 16 / 255 with alpha to mask: FM3_TREE_CUT)
uniform bool clamp_v = false;  // *_clampv_* shaders (2026-12-02): the game samples V clamped (Fujimi's mountain cards: wrapped, they drew
// translucent wedges of mountain into the sky)

vec3 to_linear(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

// The UV with V clamped half a texel inside the texture (clamp_v), for a texture tex_h texels high.
vec2 fm3_baked_uv(vec2 uv, int tex_h) {
	if (clamp_v) {
		float hv = 0.5 / float(tex_h);
		uv.y = clamp(uv.y, hv, 1.0 - hv);
	}
	return uv;
}

// The baked colour: the texture by the lightmap's mix of ambient and sun, fogged, to linear.
vec3 fm3_baked_lit(vec3 rgb, vec3 lm, vec3 vertex) {
	return to_linear(fm3_fog(rgb * mix(ambient, sun, lm) * gain, vertex));
}

// The factor on the alpha of trees (fade_kind 1, 2: by the distance alone) and chain fences (3), as godot/static/draw_frag.glsl
// fade_factor (2026-12-13: exact; the trees' angle term was not limited and their distance counted from 0 before).
uniform int fade_kind = 1;
float fm3_tree_factor(vec3 vertex, vec3 view, vec3 normal) {
	// (2026-12-16: by the vertex's normal, as the game's vertex shader and draw_frag.glsl; the flat face's before)
	float nv = abs(dot(normalize(normal), normalize(view)));
	float d = length(vertex);
	if (fade_kind == 3) {
		return (2.3 - 1.3 * clamp((nv - 0.173648) * 1.874558, 0.0, 1.0)) * (1.0 + 3.0 * clamp((d - 100.0) * 0.0025, 0.0, 1.0));
	}
	return (fade_kind == 2 ? 1.0 : 1.2 * clamp((nv - 0.422618) * 3.515087, 0.0, 1.0)) * (1.0 + 3.0 * clamp((d - 50.0) / 450.0, 0.0, 1.0));
}

// The sun's term in light(): Final = ALBEDO * DIFFUSE_LIGHT (no ambient): the baked colour where the sun reaches,
// darker by shadow_strength (or shadow_tint) where a dynamic object shadows it. (Only the sun is a light in the viewer.)
vec3 fm3_baked_sun(float attenuation) {
	return shadow_tint.r >= 0.0 ? mix(shadow_tint, vec3(1.0), fm3_car_shadow(attenuation)) : vec3(1.0 - shadow_strength + shadow_strength * fm3_car_shadow(attenuation));
}
