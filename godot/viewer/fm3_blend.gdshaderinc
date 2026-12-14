// FM3's multi-texture track shaders (tools/fm3_families.py), lit like fm3_baked.gdshader: the albedo times
// lerp(ambient c247, sun c248, lightmap) on raw (gamma-space) values, converted to linear for Godot's linear tone mapper.
//   mode 1 terrain blend: lerp(t0 * tint0 [* vertex rgb], t1 * lerp(1, tint1, vertex alpha), mask.r)
//        t0 at UV * scale0, t1 at CUSTOM0.xy * scale1 (glTF TEXCOORD_2), mask at CUSTOM0.zw (TEXCOORD_3)
//   mode 2 road: tex1 (the surface, at CUSTOM0.xy = UV0) * 0.34 * grain / grain_mean; grain t0 at UV (world x, z) * scale0
//   mode 3 paint: lerp(0.16 * grain, tint1, tex1.a)
//   mode 4 edge: lerp(dirt (tex2 at CUSTOM0.xy * scale2), road, tex3.r at CUSTOM0.zw); mode 5 mix: lerp(base, layer, mask.r); mode 6 curb: t0 * lerp(tint0, 1, t1.g)
//   mode 7 refl (windows): lerp(t0 lit, environment, t0.a * tint0.x * fresnel)
// (fm3_blend.gdshader: opaque; fm3_blend_alpha.gdshader: FM3_ALPHA, modes 13-14 blend by their opacity)
#include "res://viewer/fm3_fog.gdshaderinc"
#include "res://viewer/fm3_carshadow.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D tex1 : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D tex2 : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D tex3 : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec2 scale2 = vec2(1.0);
uniform sampler2D tex4 : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;  // mode 20: Blend_B
uniform vec2 scale3 = vec2(1.0);
uniform vec4 rot4 = vec4(0.0);  // mode 20: the layers' rotations (radians)
uniform bool shldr5_swap = false;  // mode 20 (test, FM3_SHLDR5_SWAP=1): Blend_B at the second UV's y / x
uniform sampler2D light_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
// The game's texture LOD biases (2026-12-01, a MapleValley capture's fetch constants): the track's diffuse textures
// at -1.1875 (456 fetches, 27 shaders), its lightmaps at -0.75 (564), a few shaders' own sampler states (the road
// grain -1.375): every distant texture a mip or more sharper than Godot's default 0. world_view.gd sets them
uniform float tex_bias = 0.0;
uniform float lm_bias = 0.0;
#ifdef FM3_MODE_CONST
const int mode = FM3_MODE_CONST;  // (world_view.gd _track_variant: one recipe per shader copy)
#else
uniform int mode = 1;
#endif
uniform bool has_lightmap = true;
uniform bool use_dlight = false;  // (decals: the light from COLOR_0, the shade map's value: fm3_track_export.py dlight)
uniform bool vclr = false;
uniform vec2 scale0 = vec2(1.0);
uniform vec2 scale1 = vec2(1.0);
uniform vec3 tint0 = vec3(1.0);
uniform vec3 tint1 = vec3(1.0);
uniform float relief_k = 0.0;  // mode 9: the normal map's relief (fm3_families.py 'relief'; 0 = off)
uniform float nrm_scale = 1.0;
uniform vec2 relief_flip = vec2(1.0);  // (tests: FM3_RELIEF_FLIP=x,y signs)
uniform vec3 add0 = vec3(0.0);  // mode 1: offsets added to the first / second layer (fm3_families.py add0 / add1)
uniform vec3 add1 = vec3(0.0);
uniform vec3 tint2 = vec3(0.0);  // mode 19: the paint colour added to the grain (P[2])
uniform float paint_chan = 0.0;
// A mip LOD bias on the base / grain texture (FM3_GRAIN_BIAS=<b>): -1 since 2026-11-26. Our box-filtered mips smoothed the
// asphalt's fine speckle away a few metres out; the game keeps it (its road detail, mean neighbour difference, 17.1 / 10.3
// near / ahead on the Sebring grid against our 14.2 / 7.5; with -1 16.9 / 10.0; CrownJewel's whole frame 6.6 -> 8.0, game
// 8.7). Per pixel: Sebring better at -2 (whole 23.9 -> 23.0), CrownJewel slightly worse (15.3 -> 15.7 at -1): added
// detail is never pixel-aligned with the game's.
uniform float grain_bias = -1.0;  // mode 19: the paint mask's channel (P[1].y: 0 = red, else green)
uniform float grain_mean = 0.5;
// The road grain as the game draws it (2026-12-02): the road shaders' t0 is a runtime ARGB8 copy of the grain whose
// colour is the file grain's luminance (MapleValley's resolve dump 0585A000 vs bix_0033c: correlation 1.000, mean 85.7
// vs 86.6), not its brown rgb. Modes 10 / 11 / 12 / 18 (road3, road2u, road2, road1); FM3_GRAIN_LUM=0: the file's rgb.
uniform bool grain_lum = true;
uniform int debug_out = 0;
uniform int spec_mask_mode = 0;  // tests (FM3_SPEC_MASK): 0 the grain file's alpha, 1 zero, 2 the grain's luminance
vec3 fm3_grain(vec3 g) {
	return grain_lum ? vec3(dot(g, vec3(0.299, 0.587, 0.114))) : g;
}
// mode 3 (track paint): the game's stripes are brighter than tint1 (CrownJewel pit lane white 232 vs 210, orange 231 vs
// 220); x1.1 fitted on the grid (stripe crop 24.0 -> 23.0; coverage below 1 or the asphalt grain through the paint
// scored worse)
uniform float paint_gain = 1.1;
uniform vec3 ambient = vec3(0.14, 0.14, 0.18);  // FM3 PS c247
uniform vec3 sun = vec3(1.58, 1.57, 1.5);  // FM3 PS c248
uniform float unlit_level = 0.6;  // without a lightmap
uniform float shadow_strength = 0.85;  // (linear: FM3 darkens shadowed ground to ~0.42 of its gamma-space value, 0.42^2.2 = 0.15)
// The shadowed light per channel (linear), when set: the track's ShadowColor (gamma) ^ 2.2 (world_view.gd
// _apply_track_light); shadow_tint.r < 0 = the single shadow_strength above.
uniform vec3 shadow_tint = vec3(-1.0);
uniform vec3 env_zenith = vec3(0.40, 0.58, 0.74);  // mode 7: the reflected environment (gamma space), a sky gradient
uniform vec3 env_horizon = vec3(0.45, 0.52, 0.56);  // (the track's surroundings: hills, trees, haze)
uniform vec3 env_ground = vec3(0.16, 0.16, 0.14);

// The road's sun specular (the shadowed variants of the road shaders, disassembled and run in tools/fir_vs.py against a
// live capture's constants): m = lerp(road_spec.x, road_spec.y, mask) + lerp(road_spec.w, road_spec.z, skid);
// spec = m * max(0, (lightmap.r - road_gloss.z) / (road_gloss.w - road_gloss.z)) * pow(N.H, lerp(road_gloss.x,
// road_gloss.y, m)), added in gamma space (unclamped: it saturates to white facing a low sun). mask = the base texture's
// alpha; skid = a per-shader channel (road_spec_mask below). road_spec = TrackSettings RoadSpecular, RoadSpecular2,
// RoadSkid, RoadSkid2; road_gloss = RoadGlossiness, RoadGlossiness2, RoadLightmapDarkPoint, RoadLightmapLightPoint.
uniform float road1_gain = 1.0;  // (0.85 until 2026-11-25: it stood in for the display table, fm3_exposure.gdshader)
uniform bool road_spec_on = false;
// The lightmap gate saturated to 0..1 (2026-11-30): unclamped it reached (1 - dark) / (light - dark), 4x on the
// Nordschleife (dark 0.20, light 0.40): its grid's road glare clipped white (253, 99% of the region) where the game's
// is 184; clamped 172. CrownJewel live 13.4 / 13.8 / 10.9 -> 13.3 / 13.8 / 10.8. FM3_ROAD_GATE_CLAMP=0: unclamped.
uniform bool road_gate_clamp = true;
uniform bool road_skid_sat = true;  // (the game saturates the skid term: ps bd874dc8)
uniform vec4 road_spec = vec4(0.4, 0.7, -2.0, -0.5);
uniform vec4 road_gloss = vec4(10.0, 20.0, 0.5, 0.75);
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);  // towards the sun, world space

varying vec4 uv23;  // glTF TEXCOORD_2 (xy) and TEXCOORD_3 (zw), Godot's CUSTOM0 (vertex stage only)
varying vec3 v_lit;  // (the light of this pixel, for light()'s shadow)

// A reflective material's own cube (2026-12-13; fm3_track_export.py cube_png: D3D's faces +X -X +Y, -Y +Z -Z as 3 x 2 in one picture),
// in the game's directions (its world's z is ours mirrored). The level from the direction's change a pixel.
vec3 fm3_cube(sampler2D t, vec3 r) {
	vec3 d = normalize(r) * vec3(1.0, 1.0, -1.0);
	vec3 a = abs(d);
	float f, m;
	vec2 s;
	if (a.x >= a.y && a.x >= a.z) {
		f = d.x > 0.0 ? 0.0 : 1.0;
		m = a.x;
		s = vec2(d.x > 0.0 ? -d.z : d.z, -d.y);
	} else if (a.y >= a.z) {
		f = d.y > 0.0 ? 2.0 : 3.0;
		m = a.y;
		s = vec2(d.x, d.y > 0.0 ? d.z : -d.z);
	} else {
		f = d.z > 0.0 ? 4.0 : 5.0;
		m = a.z;
		s = vec2(d.z > 0.0 ? d.x : -d.x, -d.y);
	}
	float n = float(textureSize(t, 0).y) * 0.5;
	float l = clamp(log2(max(max(length(dFdx(d)), length(dFdy(d))), 1e-6) * n * 0.5 / m), 0.0, 5.0);
	float h = 0.5 * exp2(ceil(l)) / n;
	vec2 uv = clamp(s / m * 0.5 + 0.5, h, 1.0 - h);
	return textureLod(t, (vec2(mod(f, 3.0), floor(f / 3.0)) + uv) / vec2(3.0, 2.0), l).rgb;
}


void vertex() {
	uv23 = CUSTOM0;
}

vec2 fm3_rot(vec2 p, float a) {
	return vec2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a));
}

// (a blend layer at the game's diffuse bias; a macro: Godot refuses one function for samplers with different filters)
// (each texture at the game's own bias, as godot/static/draw_frag.glsl fm3_bi)
float fm3_bi(int k) {
	return tex_bias <= 0.0 ? tex_bias : -float((uint(tex_bias) >> uint(6 * k)) & 63u) / 32.0;
}
#define fm3_tb(k, s, uv) texture(s, uv, fm3_bi(k))

// The colour's upper bound (FM3_HDR=1, 2026-12-01: above 1 kept, the viewport in floating point, the exposure pass
// mapping it down as the game's final pass maps its HDR scene: MapleValley's road glare is 1-2.7x white in the game's own
// code (tools/research/roadprobe.py with its RoadSpec), so ours clipped flat where the game's keeps the asphalt's grain)
uniform float out_max = 1.0;

vec3 to_linear(vec3 c) {
	c = clamp(c, 0.0, out_max);
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void fragment() {
	fm3_wpos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 a;
	float alpha_v = 1.0;
	vec3 late_ = vec3(0.0);
	float spec_mask = -1.0;  // >= 0: this mode has the road specular (the base texture's alpha)
	float spec_skid = 0.0;
	if (mode == 1) {
		vec3 t0 = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb * tint0;
		vec3 t1 = fm3_tb(1, tex1, uv23.xy * scale1).rgb;
		float m = fm3_tb(2, tex2, uv23.zw).r;
		if (vclr) {
			t0 *= COLOR.rgb;
			t1 *= mix(vec3(1.0), tint1, COLOR.a);
		} else {
			t1 *= tint1;  // (the second layer's own tint: shldr_blnd_3's P[1]; 1 in the older recipes)
		}
		a = mix(t0 + add0, t1 + add1, m);  // (the rdedg_* edges' offsets: low kinds A + P[0], high kinds B + P[3])
	} else if (mode == 23) {
		// rdedg_ovly_blnd_diff_spec_3 (disassembled): the overlay of V.rgb on lerp(A, B, V.a)
		vec3 ea = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		vec3 eb = fm3_tb(1, tex1, UV * scale1).rgb;
		vec4 ev = fm3_tb(2, tex2, uv23.zw * scale2);
		vec3 em = mix(ea, eb, ev.a);
		a = mix(2.0 * em * ev.rgb, 1.0 - 2.0 * (1.0 - em) * (1.0 - ev.rgb), step(0.5, ev.rgb));
	} else if (mode == 22) {
		// rdedg_blnd_diff_opac_3 (disassembled): the road_blnd_2 colour, opacity = tex2's red at uv23.zw x scale2
		vec3 g = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		vec3 v = fm3_tb(1, tex1, uv23.xy * scale1).rgb;
		a = g * tint0 + v * (g + tint1 - g * tint0);
		alpha_v = fm3_tb(2, tex2, uv23.zw * scale2).r;
	} else if (mode == 24) {
		// shldr_*_vclr_rndm (the GP's run-offs, disassembled): the texture mixed with itself turned, by a random map; x vertex
		// colour x gain; the skid marks where the vertex colour's alpha is
		vec3 la = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		vec3 lb = fm3_tb(1, tex1, fm3_rot(UV * scale0, rot4.x)).rgb;
		vec3 b_ = mix(la, lb, fm3_tb(2, tex2, UV * scale1).rgb);
		a = b_ * tint0 * COLOR.rgb * mix(vec3(1.0), mix(tint1, vec3(1.0), fm3_tb(3, tex3, uv23.xy * scale2).rgb), COLOR.a);
	} else if (mode == 26) {
		// shldr_blnd_skid_spec_4 (the Benchmark track's shoulders, disassembled)
		vec3 b_ = mix(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb, fm3_tb(1, tex1, UV * scale1).rgb, fm3_tb(2, tex2, uv23.xy).r);
		a = mix(b_ * tint0, b_, fm3_tb(3, tex3, uv23.xy).rgb) * COLOR.rgb;
	} else if (mode == 27) {
		// shldr_blnduv2_spec_vclr_mix_4 (disassembled)
		vec4 v_ = fm3_tb(2, tex2, uv23.xy * scale1);
		vec3 b_ = mix(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb, fm3_tb(1, tex1, fm3_rot(UV * scale0, rot4.x)).rgb, v_.b) * COLOR.rgb + COLOR.a * tint0;
		a = mix(b_, fm3_tb(3, tex3, (rot4.y > 0.5 ? uv23.zw : UV) * scale2).rgb * tint1, v_.r);
	} else if (mode == 25) {
		// shldr_blnd_2uv_spec_vclr_3 (CrownJewel's rumble strips, disassembled)
		vec3 la = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb * COLOR.rgb + COLOR.a * tint0;
		a = mix(la, fm3_tb(1, tex1, uv23.xy * scale1).rgb * tint1, fm3_tb(2, tex2, uv23.zw).rgb);
	} else if (mode == 21) {
		// shldr_blnd_spec_2 (disassembled): A x B x P[0].z, A at UV x scale0, B at the lightmap's UV x scale1
		a = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb * fm3_tb(1, tex1, uv23.xy * scale1).rgb * tint0.x;
	} else if (mode == 20) {
		// shldr_blnd_spec_uv2_5 (the Nordschleife's verges, disassembled): lerp(lerp(A, B, Blend_A.a), C, Blend_B.a)
		vec2 b = UV;
		vec2 s2 = uv23.xy;
		vec3 la = texture(albedo_tex, b * scale0, grain_bias + fm3_bi(0)).rgb;
		vec3 lb = fm3_tb(1, tex1, fm3_rot(b * scale0, rot4.x)).rgb;
		float ma = fm3_tb(2, tex2, fm3_rot(s2 * scale1, rot4.y)).b;  // (2026-12-13: the masks' blue: draw_frag.glsl)
		vec3 lc = fm3_tb(3, tex3, fm3_rot(b * scale2, rot4.z)).rgb;
		float mb = fm3_tb(1, tex4, fm3_rot((shldr5_swap ? uv23.wz : uv23.zw) * scale3, rot4.w)).b;  // (Blend_B's UV: the second's or the lightmap's)
		a = mix(mix(la, lb, ma), lc, mb);
	} else if (mode == 16) {
		// shldr_blnd_spec_vclr_dualmix_4 (disassembled, simplified): lerp(A * tint0, B * tint1, v.g) * vertex colour
		vec3 la = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb * tint0;
		vec3 lb = fm3_tb(1, tex1, uv23.xy * scale1).rgb * tint1;
		a = mix(la, lb, fm3_tb(3, tex3, uv23.zw).g) * COLOR.rgb;
	} else if (mode == 15) {
		// palette props (diff_clr_spec_2, disassembled): t0 * gain * lerp(t0, palette colour, mask.a)
		vec3 t0 = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		vec4 pm = fm3_tb(1, tex1, uv23.xy * scale1);
		a = t0 * tint0.x * (rot4.w > 0.5 ? mix(t0 * rot4.xyz, tint1, pm.r) : mix(t0, tint1, pm.r));  // (rot4: diff_2clr_spec_2's second colour)
	} else if (mode == 13) {
		// rdedg_diff_opac_2 (road-edge decals, disassembled): t0 at UV * scale0, opacity = t1.a at CUSTOM0.xy * scale1
		a = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		alpha_v = fm3_tb(1, tex1, uv23.xy * scale1).a;
		// (2026-12-14) x tint0 and the sun's shine t0 x add0.x, power add0.y, where the track is sunlit
		if (add0.x > 0.0) {
			vec3 L = normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz);
			float nh = clamp(dot(normalize(NORMAL), normalize(VIEW + L)), 0.0, 1.0);
			float gate = clamp((texture(light_tex, UV2, lm_bias).r - road_gloss.z) / max(road_gloss.w - road_gloss.z, 1e-4), 0.0, 1.0);
			late_ = a * (add0.x * gate * pow(max(nh, 1e-6), max(add0.y, 0.01)) * (road_spec_on ? 1.0 : 0.0));
		}
		a *= tint0;
	} else if (mode == 18) {
		// road_blnd_2 (disassembled): g * tint0 + v * (g + tint1 - g * tint0)
		vec4 g = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0));
		vec3 v = fm3_tb(1, tex1, uv23.xy * scale1).rgb;
		// (2026-11-25: the 1.11-1.22x was the console's display table, now in fm3_exposure.gdshader; road1_gain is 1)
		// x road1_gain: FITTED, not from the code: with the formula alone the road came out 1.11-1.22x the game's on both
		// CrownJewel's grid and Motegi (cause open: the grain's sampling?)
		vec3 gg = fm3_grain(g.rgb);
		a = (gg * tint0 + v * (gg + tint1 - gg * tint0)) * road1_gain;
		spec_mask = g.a;
		spec_skid = v.r;
	} else if (mode == 19) {
		// shldr_4clr_blnd_mask (painted asphalt, disassembled): g' = grain + mask * P[2],
		// g' * P[0] + v * (g' + P[4] - g' * P[0]) (fm3_families.py paint4)
		vec3 g = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		vec4 mk = fm3_tb(1, tex1, uv23.xy * scale1);
		vec3 gp = g + (paint_chan == 0.0 ? mk.r : mk.g) * tint2;
		vec3 v = fm3_tb(2, tex2, uv23.zw * scale2).rgb;
		a = gp * tint0 + v * (gp + tint1 - gp * tint0);
	} else if (mode == 17) {
		// rdline_blnd_diff_spec_opac_3 (disassembled): lerp(tint0, t0, t1) * tint1.x, opacity = tex2.a at UV * scale2
		vec4 t0 = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0));
		a = mix(tint0, t0.rgb, fm3_tb(1, tex1, uv23.xy * scale1).rgb) * tint1.x;
		alpha_v = fm3_tb(2, tex2, UV * scale2).a;
	} else if (mode == 14) {
		// rdline_blnd_diff_opac_2 (road lines, disassembled): lerp(tint0, t0, t1) * tint1.x, opacity t0.a
		vec4 t0 = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0));
		a = mix(tint0, t0.rgb, fm3_tb(1, tex1, uv23.xy * scale1).rgb) * tint1.x;
		alpha_v = t0.a;
	} else if (mode == 11 || mode == 12) {
		// road_2blnd_uv3_3 (11) / road_2blnd_3 (12), disassembled
		vec4 g = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0));
		vec3 c = fm3_tb(1, tex1, uv23.xy * scale1).rgb;
		float v = fm3_tb(2, tex2, uv23.zw * scale2).g;
		vec3 gg = fm3_grain(g.rgb);
		a = mode == 11 ? mix(g.a * tint0, (gg + tint1) * c, v) : gg * tint0 + v * c * (gg + tint1 - gg * tint0);
		spec_mask = g.a;
		spec_skid = mode == 11 ? c.g * v : v;
	} else if (mode == 10) {
		// road_3clr_blnd_2 (disassembled): grain * tint0 + v * (grain + tint1 - grain * tint0), v = t1.rgb * t1.a
		vec3 g = fm3_grain(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb);
		vec4 t1 = fm3_tb(1, tex1, uv23.xy * scale1);
		a = g * tint0 + t1.rgb * t1.a * (g + tint1 - g * tint0);
		spec_mask = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).a;
		spec_skid = t1.r * t1.a;
	} else if (mode == 9) {
		// three layers by a value texture (terr_blnd_spec_norm_5, disassembled): lerp(lerp(A, B, v.g), C, v.b) * v.r * tint0
		vec3 v = fm3_tb(2, tex2, uv23.zw).rgb;
		vec3 la = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		vec3 lb = fm3_tb(1, tex1, uv23.xy * scale1).rgb;
		vec3 lc = fm3_tb(3, tex3, UV * scale2).rgb;
		a = mix(mix(la, lb, v.g), lc, v.b) * v.r * tint0;
	} else if (mode == 32) {
		// rdedg_blnd_diff_spec_decal_high_6 / _low_6 (LeMans' striped shoulders, disassembled): rot4 = the road's scale, 1 = low
		bool lo = rot4.y > 0.5;
		vec3 rd = texture(albedo_tex, (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xz * vec2(1.0, -1.0) * rot4.x, fm3_bi(0)).rgb;
		vec2 u0 = UV * scale0, u1 = uv23.xy * scale1;
		vec4 dc = fm3_tb(3, tex3, lo ? u0 : u1);
		float v = fm3_tb(2, tex2, uv23.zw).r;
		a = mix(fm3_tb(1, tex1, lo ? u1 : u0).rgb * tint0, rd + tint1 + (dc.rgb - rd) * dc.a, lo ? 1.0 - v : v);
	} else if (mode == 31) {
		// road_blnd_diff_spec(_unlit)_3 and rdedg_blnd_diff_spec_bump_4 (disassembled): rot4 = the asphalt's scale, the bump's v scale, its
		// world scale, 0 the road / 1 its edge / 2 without the sun's angle
		vec2 xz = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xz * vec2(1.0, -1.0);
		bool ed = rot4.w > 0.5 && rot4.w < 1.5;
		vec4 rd = texture(albedo_tex, xz * rot4.x, grain_bias + fm3_bi(0));
		vec4 sk = fm3_tb(1, tex1, uv23.xy);
		vec4 b1 = fm3_tb(2, tex2, (ed ? uv23.zw : UV) * vec2(1.0, rot4.y));
		float m = 1.0 - (1.0 - fm3_tb(2, tex2, xz * rot4.z).g) * sk.a;
		float e = ed ? b1.r : 1.0;
		m *= ed ? b1.a : 1.0 - (1.0 - b1.a) * sk.a;
		vec3 g = (rd.rgb + tint0) * m * e * e * e;
		a = g * mix(tint1, vec3(1.0), sk.rgb);
		float ks = mix(road_spec.x, road_spec.y, rd.a * m) + clamp(mix(road_spec.w, road_spec.z, sk.r), 0.0, 1.0);
		float pw = mix(road_gloss.x, road_gloss.y, ks);
		if (ed) {
			vec4 sh = fm3_tb(3, tex3, UV * scale0);
			a = mix(sh.rgb * b1.a, a, e);
			ks = mix(add0.x * sh.a * b1.a * b1.a, ks, e);
			pw = mix(add0.y, pw, e);
		}
		vec3 N = normalize(NORMAL);
		vec3 L = normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz);
		float nl = rot4.w > 1.5 ? 1.0 : mix(1.0, dot(N, L), e);
		float gate = clamp((texture(light_tex, UV2, lm_bias).r - road_gloss.z) / max(road_gloss.w - road_gloss.z, 1e-4), 0.0, 1.0);
		float nh = clamp(dot(N, normalize(VIEW + L)), 0.0, 1.0);
		late_ = vec3(nl * max(ks * gate, 0.0) * pow(max(nh, 1e-6), max(pw, 0.01)) * (road_spec_on ? 1.0 : 0.0));
		a *= nl;
	} else if (mode == 30) {
		// rdedg_blnd_diff_spec_ovly_blur_4 (CrownJewel's road edges, disassembled)
		vec3 g = fm3_tb(3, tex3, (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xz * vec2(1.0, -1.0) * rot4.x).rgb;
		vec4 o = fm3_tb(1, tex1, uv23.xy);
		a = mix(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb, mix(g * tint0, g + tint1, o.a) * o.rgb, fm3_tb(2, tex2, uv23.zw).rgb);
	} else if (mode == 29) {
		// the reflective shaders (fm3_families.reflective): rot4 = gain, glow, the alpha's floor, kind
		vec4 S = fm3_tb(0, albedo_tex, UV * scale0), D = fm3_tb(1, tex1, uv23.xy * scale1);
		vec3 C = fm3_cube(tex2, (INV_VIEW_MATRIX * vec4(reflect(-VIEW, NORMAL), 0.0)).xyz);
		vec3 R = C * (tint0.x * S.a);
		alpha_v = mix(rot4.z, 1.0, D.a);
		if (rot4.w < 0.5 || rot4.w > 2.5) {
			a = (D.rgb * (1.0 + rot4.y * D.a) + R) * rot4.x;
			if (rot4.w > 2.5) {
				alpha_v = mix(rot4.z, 1.0, fm3_tb(1, tex4, uv23.xy * scale2).a);
			}
		} else if (rot4.w < 1.5) {
			a = D.rgb * (R + mix(D.rgb, tint1, fm3_tb(1, tex4, uv23.xy).r)) * rot4.x;
		} else {
			a = D.rgb;
			late_ = C * S.a;
		}
	} else if (mode == 28) {
		// terr_blnd_spec_4 (disassembled): lerp(A x B.a, C, V), each channel by its own
		vec3 la = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb * fm3_tb(1, tex1, uv23.xy * scale1).r;
		a = mix(la, fm3_tb(3, tex3, UV * scale2).rgb, fm3_tb(2, tex2, uv23.zw).rgb);
	} else if (mode == 8) {
		// overlay blend (road_diff_spec_ovly_2, disassembled): t1 < 0.5 ? 2 t0 t1 : 1 - 2 (1 - t0)(1 - t1)
		vec3 t0 = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
		vec3 t1 = fm3_tb(1, tex1, uv23.xy * scale1).rgb;
		a = mix(2.0 * t0 * t1, 1.0 - 2.0 * (1.0 - t0) * (1.0 - t1), step(0.5, t1));
		spec_mask = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).a;
		spec_skid = t1.r;
	} else if (mode == 7) {
		a = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb;
	} else if (mode == 6) {
		a = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb * mix(tint0, vec3(1.0), fm3_tb(1, tex1, uv23.xy * scale1).g);
	} else if (mode == 5) {
		a = mix(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb, fm3_tb(1, tex1, uv23.xy * scale1).rgb, fm3_tb(2, tex2, uv23.zw).r);
	} else {
		vec3 grain = vec3(dot(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb, vec3(0.299, 0.587, 0.114))) / max(grain_mean, 0.05);  // (luminance: the game's asphalt is neutral grey)
		vec4 s = fm3_tb(1, tex1, uv23.xy * scale1);
		if (mode == 2) {
			a = s.rgb * 0.34 * grain;
			spec_mask = texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).a;
			spec_skid = s.r;
		} else if (mode == 4) {
			vec3 dirt = fm3_tb(2, tex2, uv23.xy * scale2).rgb;
			float m = fm3_tb(3, tex3, uv23.zw).r;
			a = mix(dirt, s.rgb * 0.34 * grain, m);
		} else {
			a = mix(vec3(0.16) * grain, tint1 * paint_gain, s.a);
		}
	}
	vec3 light = has_lightmap ? mix(ambient, sun, texture(light_tex, UV2, lm_bias).rgb) : vec3(unlit_level);
	if (!has_lightmap && (mode == 13 || mode == 14 || mode == 17)) {
		light = sun;  // (road decals whose one-texel lightmap is missing from the file's atlas: fm3_track_export.py, 2026-12-03)
		if (use_dlight) {
			// (2026-12-04) their light from the shade map under them (the exporter's COLOR_0: the lightmap value of the
			// surface below, as the game fills their texel at load), not the full light: dark lines in the shade
			light = mix(ambient, sun, COLOR.rgb);
		}
	}
	if (mode == 9 && relief_k > 0.0) {
		// (2026-12-01) the terrain's normal map (tex4, at UV x nrm_scale) lights it as the game's in-race shader does:
		// light x (1 + k (N_map.L - N.L)); the tangent frame from screen derivatives (no tangents in the scene)
		vec2 nuv = UV * nrm_scale;
		vec2 nt = texture(tex4, nuv).rg * 2.0 - 1.0;
		nt *= relief_flip;
		vec3 nn = vec3(nt, sqrt(max(1.0 - dot(nt, nt), 0.0)));
		vec3 N0 = normalize(NORMAL);
		vec3 dp1 = dFdx(VERTEX), dp2 = dFdy(VERTEX);
		vec2 du1 = dFdx(nuv), du2 = dFdy(nuv);
		vec3 dp2p = cross(dp2, N0), dp1p = cross(N0, dp1);
		vec3 Tt = dp2p * du1.x + dp1p * du2.x;
		vec3 Bt = dp2p * du1.y + dp1p * du2.y;
		float im = inversesqrt(max(max(dot(Tt, Tt), dot(Bt, Bt)), 1e-12));
		vec3 Nm = normalize(Tt * im * nn.x + Bt * im * nn.y + N0 * nn.z);
		vec3 Lv = normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz);
		light *= max(1.0 + relief_k * (dot(Nm, Lv) - dot(N0, Lv)), 0.0);
	}
	vec3 c = a * light + late_;
	if (road_spec_on && spec_mask >= 0.0 && has_lightmap && spec_mask_mode == 1) {
		spec_mask = 0.0;
	} else if (road_spec_on && spec_mask >= 0.0 && has_lightmap && spec_mask_mode == 2) {
		spec_mask = dot(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).rgb, vec3(0.299, 0.587, 0.114));
	}
	if (road_spec_on && spec_mask >= 0.0 && has_lightmap) {
		// (2026-12-04, the road's ps bd874dc8 in ReGPU's HLSL: the skid term is saturated, lerp(RoadSkid2, RoadSkid,
		// skid) in 0..1: MapleValley's RoadSkid2 2.01 put ours at 2 where the game's stops at 1, its glare; FM3_SKID_SAT=0
		// = unclamped as before)
		float skid_t = mix(road_spec.w, road_spec.z, spec_skid);
		float m = mix(road_spec.x, road_spec.y, spec_mask) + (road_skid_sat ? clamp(skid_t, 0.0, 1.0) : skid_t);
		float gate = max(0.0, (texture(light_tex, UV2, lm_bias).r - road_gloss.z) / max(road_gloss.w - road_gloss.z, 1e-4));
		if (road_gate_clamp) {
			gate = min(gate, 1.0);
		}
		vec3 l = normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz);
		vec3 h = normalize(VIEW + l);
		float nh = max(dot(normalize(NORMAL), h), 0.0);
		c += vec3(max(m, 0.0) * gate * pow(nh, max(mix(road_gloss.x, road_gloss.y, m), 1.0)));
	}
	if (mode == 7) {
		vec3 r = (INV_VIEW_MATRIX * vec4(reflect(-VIEW, NORMAL), 0.0)).xyz;
		vec3 env = r.y > 0.0 ? mix(env_horizon, env_zenith, sqrt(r.y)) : mix(env_horizon, env_ground, sqrt(-r.y));
		float k = clamp(texture(albedo_tex, UV * scale0, grain_bias + fm3_bi(0)).a * tint0.x, 0.0, 1.0);
		float fres = 0.35 + 0.65 * pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
		c = mix(c, env, k * fres);  // reflective glazing replaces the base where the mask says so
	}
	v_lit = light;
	ALBEDO = to_linear(fm3_fog(c, VERTEX));
	if (debug_out == 1) { ALBEDO = to_linear(a); }  // (tests, FM3_BLEND_DEBUG=1: the unlit colour)
	if (debug_out == 2) { ALBEDO = to_linear(light / 2.5); }  // (=2: the light alone)
	if (debug_out == 3) { ALBEDO = vec3(UV2, has_lightmap ? 1.0 : 0.0); }  // (=3: UV2 as colour, blue = has_lightmap)
	if (debug_out == 4) { ALBEDO = texture(light_tex, UV2, lm_bias).rgb; }  // (=4: the lightmap sample)
#ifdef FM3_ALPHA
	ALPHA = alpha_v;
#endif
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		float s_ = fm3_car_shadow(ATTENUATION);
		if (shadow_tint.r >= 0.0) {
			// (2026-12-14, as draw_frag.glsl shade_light: the share of the light that is left)
			vec3 l2_ = min(v_lit, mix(ambient, sun, mix(pow(shadow_tint, vec3(1.0 / 2.2)), vec3(1.0), s_)));
			DIFFUSE_LIGHT += pow(clamp(l2_ / max(v_lit, vec3(0.001)), vec3(0.0), vec3(1.0)), vec3(2.2));
		} else {
			DIFFUSE_LIGHT += vec3(1.0 - shadow_strength + shadow_strength * s_);
		}
	}
}
