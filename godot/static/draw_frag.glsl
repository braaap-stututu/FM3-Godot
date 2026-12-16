// Every opaque track material (STATIC-WORLD.md 5). The recipes are viewer/fm3_blend.gdshaderinc's, taken over mechanically
// (2026-12-12; view space became world space), mode 0 is viewer/fm3_baked: keep them in step with those files.
layout(constant_id = 0) const int MODE = 0;
layout(constant_id = 1) const bool TWO_SIDED = false;
layout(constant_id = 2) const bool CAR_SHADOW = false;
layout(constant_id = 3) const int CUT = 0;   // 1 cut out below alpha_cut, 2 with alpha to coverage (fm3_baked_cut), 3 blended
layout(constant_id = 4) const bool DEPTH_CUT = false; // (2026-12-16) the cut-outs' own depth pass: the coverage alone, no colour

layout(location = 0) in vec3 v_wpos;
layout(location = 1) in vec3 v_nrm;
layout(location = 2) in vec4 v_uv;
layout(location = 3) in vec4 v_uv23;
layout(location = 4) in vec4 v_col;
layout(location = 5) in flat uint v_mat;
layout(location = 6) centroid in vec2 v_luv;
layout(location = 0) out vec4 o_color;

layout(set = 0, binding = 5, std430) readonly buffer Materials { Material materials[]; };
layout(set = 0, binding = 6) uniform sampler samp;
layout(set = 0, binding = 7) uniform samplerShadow shadow_samp;
layout(set = 0, binding = 8) uniform texture2D shadow_atlas;
struct DirLight {       // light_data_inc.glsl DirectionalLightData
	vec3 direction; float energy; vec3 color; float size; float specular; uint mask; float softshadow_angle; float soft_shadow_scale;
	uint blend_splits; float shadow_opacity; float fade_from; float fade_to; uvec2 pad; uint bake_mode; float volumetric_fog_energy;
	vec4 shadow_bias; vec4 shadow_normal_bias; vec4 shadow_transmittance_bias; vec4 shadow_z_range; vec4 shadow_range_begin;
	vec4 shadow_split_offsets; mat4 shadow_matrix[4]; vec4 uv_scale12; vec4 uv_scale34;
};
layout(set = 0, binding = 9, std140) uniform DirLights { DirLight lights[MAX_DIR_LIGHTS]; };
layout(set = 1, binding = 0) uniform texture2D textures_[TEX_COUNT];

#ifdef UNIFORM_TEX      // (test: the index taken as the same for the whole wave; AMD may mix draws in one)
#define TX(t) textures_[t]
#else
#define TX(t) textures_[nonuniformEXT(t)]
#endif
#ifdef ONE_TEXEL         // (test: the shading without its texture reads' bandwidth)
#define TB(t, uv, b) textureLod(sampler2D(TX(t), samp), uv, 20.0)
#else
#define TB(t, uv, b) texture(sampler2D(TX(t), samp), uv, b)
#endif
// Each texture at the game's own mip bias (2026-12-14, tools/fm3_bias.py): M.bias.x > 0: four of them, six bits each, in 32nds below 0
// (tex.x, .y, .z, .w); else one for all.
float fm3_bi(float b, int k) {
	return b <= 0.0 ? b : -float((uint(b) >> uint(6 * k)) & 63u) / 32.0;
}
#define TK(k, t, uv) TB(t, uv, fm3_bi(M.bias.x, k))

vec3 to_linear(vec3 c) {
	c = clamp(c, 0.0, V.misc.w);
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}
vec3 fm3_fog(vec3 c) {
	float f = clamp(distance(v_wpos, V.cam.xyz) * V.fog_k.x + V.fog_k.y, 0.0, V.fog_k.z) * V.fog_k.w;
	return mix(c, V.fog_color.rgb, f);
}
vec3 fm3_grain(vec3 g) {
	return V.env_ground.w > 0.5 ? vec3(dot(g, vec3(0.299, 0.587, 0.114))) : g;
}
vec2 fm3_rot(vec2 p, float a) {
	return vec2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a));
}

// Godot's directional shadow (scene_forward_clustered.glsl, the path without light angular size), but only where a car's
// shadow may show at all: fm3_carshadow.gdshaderinc's weight first, the map only when it is above 0.
float car_shadow() {
	if (V.cull.w == 0u || V.car_k.w < 0.5) {
		return 1.0;
	}
	float w = 0.0;
	int n = int(V.car_k.x);
	for (int i = 0; i < n; i++) {
		vec2 c = (i & 1) == 0 ? V.cars[i >> 1].xy : V.cars[i >> 1].zw;
		w = max(w, 1.0 - smoothstep(V.car_k.y, V.car_k.z, distance(v_wpos.xz, c)));
	}
	if (w <= 0.0) {
		return 1.0;
	}
	int li = -1;    // the sun that lights the track (the cabin's own sun has only the cockpit's layers)
	for (int i = 0; i < int(min(V.cull.w, uint(MAX_DIR_LIGHTS))) && li < 0; i++) {
		li = (lights[i].mask & 1u) != 0u ? i : -1;
	}
	if (li < 0 || lights[li].shadow_opacity <= 0.001) {
		return 1.0;
	}
	vec3 vertex = (V.view * vec4(v_wpos, 1.0)).xyz;
	vec3 gn = normalize(mat3(V.view) * v_nrm);
	if (TWO_SIDED && !gl_FrontFacing) {
		gn = -gn;
	}
	vec3 ld = lights[li].direction;
	float depth_z = -vertex.z;
	int s = depth_z < lights[li].shadow_split_offsets.x ? 0 : (depth_z < lights[li].shadow_split_offsets.y ? 1 : (depth_z < lights[li].shadow_split_offsets.z ? 2 : 3));
	float blur = lights[li].shadow_split_offsets.x / lights[li].shadow_split_offsets[s];
	vec3 nb = gn * (1.0 - max(0.0, dot(ld, -gn))) * lights[li].shadow_normal_bias[s];
	nb -= ld * dot(ld, nb);
	vec4 pc = lights[li].shadow_matrix[s] * vec4(vertex + ld * lights[li].shadow_bias[s] + nb, 1.0);
	pc /= pc.w;
	float sh = 0.0;
	int ns = int(V.shadow_px.z);
	if (ns == 0) {
		sh = texture(sampler2DShadow(shadow_atlas, shadow_samp), vec3(pc.xy, pc.z));
	} else {
		vec3 magic = vec3(0.06711056, 0.00583715, 52.9829189);
		float r = fract(magic.z * fract(dot(gl_FragCoord.xy, magic.xy))) * 2.0 * 3.14159265359;
		mat2 rot = mat2(vec2(cos(r), -sin(r)), vec2(sin(r), cos(r)));
		vec2 px = V.shadow_px.xy * lights[li].soft_shadow_scale * (blur + (1.0 - blur) * float(lights[li].blend_splits));
		for (int i = 0; i < ns; i++) {
			sh += texture(sampler2DShadow(shadow_atlas, shadow_samp), vec3(pc.xy + px * (rot * V.kernel[i].xy), pc.z));
		}
		sh /= float(ns);
	}
	sh = mix(sh, 1.0, smoothstep(lights[li].fade_from, lights[li].fade_to, vertex.z));
	sh = mix(1.0, sh, lights[li].shadow_opacity);
	return mix(1.0, sh, w);
}

float g_alpha = 1.0;

// The factor three kinds of FM3's cut-out shaders put on the alpha in their vertex shader (disassembled 2026-12-13), nv = |n.view|:
// trees (1) 1.2 sat(3.515 (nv - cos 65)) (1 + 3 sat((d - 50) / 450)), some by the distance alone (2); chain fences (3)
// (2.3 - 1.3 sat(1.875 (nv - cos 80))) (1 + 3 sat((d - 100) / 400)): denser seen along the wire and far away. (Until then the trees'
// first term was not limited and their distance counted from 0: too solid.)
float fade_factor(float kind, float nv, float d) {
	if (kind > 2.5) {
		return (2.3 - 1.3 * clamp((nv - 0.173648) * 1.874558, 0.0, 1.0)) * (1.0 + 3.0 * clamp((d - 100.0) * 0.0025, 0.0, 1.0));
	}
	return (kind < 1.5 ? 1.2 * clamp((nv - 0.422618) * 3.515087, 0.0, 1.0) : 1.0) * (1.0 + 3.0 * clamp((d - 50.0) / 450.0, 0.0, 1.0));
}

// fm3_baked.gdshaderinc's alpha: kept up in the smaller mips, or the tree cards' factor by their angle to the view
// (fm3_tree_factor).
void cut_out(Material M, vec2 uv, float a, vec3 VIEW) {
	float cut = M.add1.w;
	// tint2.w: the shader's own factor on the alpha (fm3_track_export 'fade'; scenes from before it: the trees' flag)
	float kind = M.tint2.w > 0.5 ? M.tint2.w : ((M.tex_b.z & MF_TREEFADE) != 0u ? 1.0 : 0.0);
	if (kind > 0.5) {
		float d = distance(v_wpos, V.cam.xyz);
#ifdef FACE_NV
		float nv = abs(dot(normalize(cross(dFdx(v_wpos), dFdy(v_wpos))), VIEW));
#else
		// (2026-12-16) the vertex's own normal, as the game's vertex shader takes it: tree cards carry normals bent outwards, so a card
		// seen edge-on stays as solid as in the game (by the flat face's normal Maple Valley's big maples showed the sky through)
		float nv = abs(dot(normalize(v_nrm), VIEW));
#endif
		a *= fade_factor(kind, nv, d);
	} else if ((M.tex_b.z & (MF_COV50 | MF_COV75)) == 0u) {  // (2026-12-13: not where the game's own coverage is known: far chain fences were a tan haze)
		a *= 1.0 + max(textureQueryLod(sampler2D(TX(M.tex.x), samp), uv).x, 0.0) * V.bias.w;
	}
	if (CUT == 2) {
		// The alpha is the coverage (2026-12-13): what the recomp draws with MSAA (its alpha to coverage), with the shader's own
		// factor above: the closest to its pictures in every region on Catalunya and Road Atlanta. COV_STEPS: the console's own
		// dither of four pixels, as a 720p single-sample picture has it (a test at half for most shaders, 0.25 / 0.5 / 0.75 / 0.75
		// for trees and chains, quarters for grass: fm3_track_export 'cov').
#ifdef COV_STEPS
		if ((M.tex_b.z & MF_COV50) != 0u) {
			g_alpha = clamp((a - 0.5) / max(fwidth(a), 0.0001) + 0.5, 0.0, 1.0);
		} else if ((M.tex_b.z & MF_COV75) != 0u) {
			g_alpha = 0.25 * (step(0.25, a) + step(0.5, a) + 2.0 * step(0.75, a));
		} else {
			g_alpha = floor(clamp(a, 0.0, 1.0) * 4.0 + 0.02) * 0.25;
		}
#else
		g_alpha = clamp(a, 0.0, 1.0);
#endif
		cut = 0.0;
	}
	if (a < cut || g_alpha <= 0.0) {
		discard;
	}
}

// The sun's highlight of the *_spec_* shaders (2026-12-13, tools/fm3_spec.py reads it from each shader's own code): strength add0.x
// + .y t.a + .z t.r, power tint2.x + .y t.a, by the lightmap as the road's (tint2.z 2: there is one).
vec3 sun_highlight(Material M, vec4 t, float lm, vec3 n, vec3 view) {
	float k = max(M.add0.x + M.add0.y * t.a + M.add0.z * t.r, 0.0) * clamp((lm - V.road_gloss.z) / max(V.road_gloss.w - V.road_gloss.z, 1e-4), 0.0, 1.0);
	float nh = dot(n, normalize(view + normalize(V.sun_dir.xyz)));
	return vec3(nh > 0.0 && k > 0.0 ? k * pow(min(nh, 1.0), max(M.tint2.x + M.tint2.y * t.a, 1.0)) : 0.0);
}


// ... and of more than the base texture (fm3_spec.highlight2): strength add0.y + tint2.x s, power tint2.y + add0.x s (3: without add0, s
// the layers' alphas mixed as their colours; 4: s the red of the specular texture tex.w at uv x scale23.zw).
vec3 sun_highlight2(Material M, float s, vec2 k0, float lm, vec3 n, vec3 view) {
	float k = (k0.y + M.tint2.x * s) * clamp((lm - V.road_gloss.z) / max(V.road_gloss.w - V.road_gloss.z, 1e-4), 0.0, 1.0);
	float nh = dot(n, normalize(view + normalize(V.sun_dir.xyz)));
	return vec3(nh > 0.0 && k > 0.0 ? k * pow(min(nh, 1.0), max(M.tint2.y + k0.x * s, 1.0)) : 0.0);
}


// A reflective material's own cube (2026-12-13; fm3_track_export.py cube_png: D3D's faces +X -X +Y, -Y +Z -Z as 3 x 2 in one picture),
// in the game's directions (its world's z is ours mirrored). The level from the direction's change a pixel.
vec3 fm3_cube(uint t, vec3 r) {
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
	float n = float(textureSize(sampler2D(TX(t), samp), 0).y) * 0.5;
	float l = clamp(log2(max(max(length(dFdx(d)), length(dFdy(d))), 1e-6) * n * 0.5 / m), 0.0, 5.0);
	float h = 0.5 * exp2(ceil(l)) / n;
	vec2 uv = clamp(s / m * 0.5 + 0.5, h, 1.0 - h);
	return textureLod(sampler2D(TX(t), samp), (vec2(mod(f, 3.0), floor(f / 3.0)) + uv) / vec2(3.0, 2.0), l).rgb;
}

float g_sh = 1.0; // (the cars' shadow here: 1 none)

// The light under a car's shadow (2026-12-14, every track shader): min(the lightmap's light, the one with the sun's part at the track's
// ShadowColor), so a shadow in the shade shows nothing; the highlights go with the shadow. Until then the whole colour x ShadowColor.
vec3 shade_light(vec3 light) {
	if (g_sh >= 1.0 || V.shadow_tint.r < 0.0) {
		return light;
	}
	return min(light, mix(V.ambient.rgb, V.sun.rgb, mix(pow(V.shadow_tint.rgb, vec3(1.0 / 2.2)), vec3(1.0), g_sh)));
}

vec3 recipe(Material M, vec2 UV, vec2 UV2, vec4 uv23, vec4 COLOR, vec3 NORMAL, vec3 VIEW) {
	vec3 late_ = vec3(0.0); // (added after the light: diff_opac_refl_3's reflection)
	float refl_s_ = 0.0;
	vec3 a;
	if (MODE == 0) {    // fm3_baked
		vec2 uv = UV;
		if ((M.tex_b.z & MF_CLAMPV) != 0u) {
			float hv = 0.5 / float(textureSize(sampler2D(TX(M.tex.x), samp), 0).y);
			uv.y = clamp(uv.y, hv, 1.0 - hv);
		}
		vec4 t = TB(M.tex.x, uv, fm3_bi(M.bias.x, 0)) * M.color;
		if (CUT == 3) {
			g_alpha = t.a;
		} else if (CUT != 0) {
			cut_out(M, uv, t.a, VIEW);
		}
		a = (M.tex_b.z & MF_VTINT) != 0u ? t.rgb * COLOR.rgb : t.rgb;
		vec3 lm = (M.tex_b.z & MF_VLIGHT) != 0u ? COLOR.rgb : TB(M.tex_b.y, UV2, M.bias.y).rgb;
		vec3 c0 = a * shade_light(mix(V.ambient.rgb, V.sun.rgb, lm)) * M.bias.w;
#ifndef NO_HIGHLIGHT
		if (M.tint2.z > 1.5 && V.sun_dir.w > 0.5) {
			c0 += g_sh * (M.tint2.z > 3.5 ? sun_highlight2(M, TK(3, M.tex.w, uv * M.scale23.zw).r, M.add0.xy, lm.r, NORMAL, VIEW) : sun_highlight(M, t, lm.r, NORMAL, VIEW));
		}
#endif
		return c0;
	}
	float alpha_v = 1.0;
	vec2 curb_spec = vec2(-1.0);  // (MODE 6: the kerb's scratches (its texture's alpha) and the value texture's red)
	float spec_mask = -1.0;  // >= 0: this MODE has the road specular (the base texture's alpha)
	float spec_skid = 0.0;
	vec4 f0_ = vec4(0.0), f1_ = vec4(0.0);  // (two layers kept for the highlight; mode 1: f0_.x the mask)
	float la_ = 0.0;         // the layers' alphas mixed as their colours (tint2.z 3: the highlight's strength)
	if (MODE == 1) {
		vec4 f0 = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), f1 = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		vec3 t0 = f0.rgb * M.tint0.rgb;
		vec3 t1 = f1.rgb;
		float m = TK(2, M.tex.z, uv23.zw).r;
		la_ = mix(f0.a, f1.a, m);
		f0_ = vec4(m, f0.a, f1.a, 0.0);
		if (((M.tex_b.z & MF_VCLR) != 0u)) {
			t0 *= COLOR.rgb;
			t1 *= mix(vec3(1.0), M.tint1.rgb, COLOR.a);
		} else {
			t1 *= M.tint1.rgb;  // (the second layer's own tint: shldr_blnd_3's P[1]; 1 in the older recipes)
		}
		a = mix(t0 + M.add0.rgb, t1 + M.add1.rgb, m);  // (the rdedg_* edges' offsets: low kinds A + P[0], high kinds B + P[3])
	} else if (MODE == 23) {
		// rdedg_ovly_blnd_diff_spec_3 (disassembled): the overlay of V.rgb on lerp(A, B, V.a)
		vec3 ea = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
		vec4 eb_ = TK(1, M.tex.y, UV * M.scale01.zw);
		vec3 eb = eb_.rgb;
		if (M.tint2.z > 8.5) {
			spec_mask = eb_.a;  // (the road's highlight, without its skid part)
		}
		vec4 ev = TK(2, M.tex.z, uv23.zw * M.scale23.xy);
		vec3 em = mix(ea, eb, ev.a);
		a = mix(2.0 * em * ev.rgb, 1.0 - 2.0 * (1.0 - em) * (1.0 - ev.rgb), step(0.5, ev.rgb));
	} else if (MODE == 22) {
		// rdedg_blnd_diff_opac_3 (disassembled): the road_blnd_2 colour, opacity = tex2's red at uv23.zw x M.scale23.xy
		vec3 g = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
		vec3 v = TK(1, M.tex.y, uv23.xy * M.scale01.zw).rgb;
		a = g * M.tint0.rgb + v * (g + M.tint1.rgb - g * M.tint0.rgb);
		alpha_v = TK(2, M.tex.z, uv23.zw * M.scale23.xy).r;
	} else if (MODE == 24) {
		// shldr_*_vclr_rndm (the GP's run-offs, disassembled): the texture mixed with itself turned, by a random map; x vertex
		// colour x gain; the skid marks where the vertex colour's alpha is
		vec3 la = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
		vec3 lb = TK(1, M.tex.y, fm3_rot(UV * M.scale01.xy, M.rot4.x)).rgb;
		vec3 b_ = mix(la, lb, TK(2, M.tex.z, UV * M.scale01.zw).rgb);
		vec3 sk = mix(M.tint1.rgb, vec3(1.0), TK(3, M.tex.w, uv23.xy * M.scale23.xy).rgb);
		a = b_ * M.tint0.rgb * COLOR.rgb * mix(vec3(1.0), sk, COLOR.a);
	} else if (MODE == 26) {
		// shldr_blnd_skid_spec_4 (the Benchmark track's shoulders, disassembled)
		vec4 f_ = mix(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), TK(1, M.tex.y, UV * M.scale01.zw), TK(2, M.tex.z, uv23.xy).r);
		vec3 b_ = f_.rgb;
		la_ = f_.a;
		f1_ = TK(3, M.tex.w, uv23.xy);
		a = mix(b_ * M.tint0.rgb, b_, f1_.rgb) * COLOR.rgb;
	} else if (MODE == 27) {
		// shldr_blnduv2_spec_vclr_mix_4 (disassembled)
		vec4 v_ = TK(2, M.tex.z, uv23.xy * M.scale01.zw);
		vec4 f_ = mix(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), TK(1, M.tex.y, fm3_rot(UV * M.scale01.xy, M.rot4.x)), v_.b);
		vec4 fc = TK(3, M.tex.w, (M.rot4.y > 0.5 ? uv23.zw : UV) * M.scale23.xy);
		a = mix(f_.rgb * COLOR.rgb + COLOR.a * M.tint0.rgb, fc.rgb * M.tint1.rgb, v_.r);
		la_ = mix(f_.a, fc.a, v_.r);
	} else if (MODE == 25) {
		// shldr_blnd_2uv_spec_vclr_3 (CrownJewel's rumble strips, disassembled)
		vec4 fa = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), fb = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		vec3 fm = TK(2, M.tex.z, uv23.zw).rgb;
		a = mix(fa.rgb * COLOR.rgb + COLOR.a * M.tint0.rgb, fb.rgb * M.tint1.rgb, fm);
		la_ = mix(fa.a, fb.a, fm.r);
	} else if (MODE == 21) {
		// shldr_blnd_spec_2 (disassembled): A x B x P[0].z, A at UV x M.scale01.xy, B at the lightmap's UV x M.scale01.zw
		vec4 fa = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0));
		a = fa.rgb * TK(1, M.tex.y, uv23.xy * M.scale01.zw).rgb * M.tint0.x;
		la_ = fa.a;
	} else if (MODE == 20) {
		// shldr_blnd_spec_uv2_5 (the Nordschleife's verges, disassembled): lerp(lerp(A, B, Blend_A.a), C, Blend_B.a)
		vec2 b = UV;
		vec2 s2 = uv23.xy;
		vec4 la = TB(M.tex.x, b * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0));
		vec4 lb = TK(1, M.tex.y, fm3_rot(b * M.scale01.xy, M.rot4.x));
		float ma = TK(2, M.tex.z, fm3_rot(s2 * M.scale01.zw, M.rot4.y)).b;  // (2026-12-13: the masks' blue, as the shader; their alpha is 1 all over: only the last layer showed)
		vec4 lc = TK(3, M.tex.w, fm3_rot(b * M.scale23.xy, M.rot4.z));
		float mb = TK(1, M.tex_b.x, fm3_rot((((M.tex_b.z & MF_SHLDR_SWAP) != 0u) ? uv23.wz : uv23.zw) * M.scale23.zw, M.rot4.w)).b;  // (Blend_B's UV: the second's or the lightmap's)
		la = mix(mix(la, lb, ma), lc, mb);
		a = la.rgb;
		la_ = la.a;
	} else if (MODE == 16) {
		// shldr_blnd_spec_vclr_dualmix_4 (disassembled, simplified): lerp(A * M.tint0.rgb, B * M.tint1.rgb, v.g) * vertex colour
		vec4 la = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), lb = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		float fm = TK(3, M.tex.w, uv23.zw).g;
		a = mix(la.rgb * M.tint0.rgb, lb.rgb * M.tint1.rgb, fm) * COLOR.rgb;
		la_ = mix(la.a, lb.a, fm);
	} else if (MODE == 15) {
		// palette props (diff_clr_spec_2, disassembled): t0 * gain * lerp(t0, palette colour, mask.a)
		vec3 t0 = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
		vec4 pm = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		a = t0 * M.tint0.x * (M.rot4.w > 0.5 ? mix(t0 * M.rot4.rgb, M.tint1.rgb, pm.r) : mix(t0, M.tint1.rgb, pm.r));  // (rot4: the second colour of diff_2clr_spec_2)
	} else if (MODE == 13) {
		// rdedg_diff_opac_2 (road-edge decals, disassembled): t0 at UV * M.scale01.xy, opacity = t1.a at CUSTOM0.xy * M.scale01.zw
		a = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
		alpha_v = TK(1, M.tex.y, uv23.xy * M.scale01.zw).a;
		// (2026-12-14) x M.tint0 and the sun's shine t0 x M.add0.x, power M.add0.y, where the track is sunlit
		if (M.add0.x > 0.0) {
			vec3 L = normalize(V.sun_dir.xyz);
			float nh = clamp(dot(normalize(NORMAL), normalize(VIEW + L)), 0.0, 1.0);
			float gate = clamp((TB(M.tex_b.y, UV2, M.bias.y).r - V.road_gloss.z) / max(V.road_gloss.w - V.road_gloss.z, 1e-4), 0.0, 1.0);
			late_ = a * (M.add0.x * gate * pow(max(nh, 1e-6), max(M.add0.y, 0.01)) * (V.sun_dir.w > 0.5 ? 1.0 : 0.0));
		}
		a *= M.tint0.rgb;
	} else if (MODE == 18) {
		// road_blnd_2 (disassembled): g * M.tint0.rgb + v * (g + M.tint1.rgb - g * M.tint0.rgb)
		vec4 g = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0));
		vec3 v = TK(1, M.tex.y, uv23.xy * M.scale01.zw).rgb;
#ifdef ROAD1_V1
		v = vec3(1.0);  // (test)
#endif
		// (2026-11-25: the 1.11-1.22x was the console's display table, now in fm3_exposure.gdshader; V.misc.y is 1)
		// x V.misc.y: FITTED, not from the code: with the formula alone the road came out 1.11-1.22x the game's on both
		// CrownJewel's grid and Motegi (cause open: the grain's sampling?)
		vec3 gg = fm3_grain(g.rgb);
		a = (gg * M.tint0.rgb + v * (gg + M.tint1.rgb - gg * M.tint0.rgb)) * V.misc.y;
		spec_mask = g.a;
		spec_skid = v.r;
	} else if (MODE == 19) {
		// shldr_4clr_blnd_mask (painted asphalt, disassembled): g' = grain + mask * P[2],
		// g' * P[0] + v * (g' + P[4] - g' * P[0]) (fm3_families.py paint4)
		vec3 g = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
		vec4 mk = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		vec3 gp = g + (M.tint2.w == 0.0 ? mk.r : mk.g) * M.tint2.rgb;
		vec3 v = TK(2, M.tex.z, uv23.zw * M.scale23.xy).rgb;
		a = gp * M.tint0.rgb + v * (gp + M.tint1.rgb - gp * M.tint0.rgb);
	} else if (MODE == 17) {
		// rdline_blnd_diff_spec_opac_3 (disassembled): lerp(M.tint0.rgb, t0, t1) * M.tint1.x, opacity = tex2.a at UV * M.scale23.xy
		vec4 t0 = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0));
		f0_ = t0;
		f1_ = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		a = mix(M.tint0.rgb, t0.rgb, f1_.rgb) * M.tint1.x;
		alpha_v = TK(2, M.tex.z, UV * M.scale23.xy).a;
	} else if (MODE == 14) {
		// rdline_blnd_diff_opac_2 (road lines, disassembled): lerp(M.tint0.rgb, t0, t1) * M.tint1.x, opacity t0.a
		vec4 t0 = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0));
		f0_ = t0;
		f1_ = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		a = mix(M.tint0.rgb, t0.rgb, M.add0.z > 0.5 ? f1_.aaa : f1_.rgb) * M.tint1.x;  // (add0.z: rdline_blnd_spec_opac_alph_3 mixes by the alpha)
		alpha_v = t0.a;
	} else if (MODE == 11 || MODE == 12) {
		// road_2blnd_uv3_3 (11) / road_2blnd_3 (12), disassembled
		vec4 g = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0));
		vec3 c = TK(1, M.tex.y, uv23.xy * M.scale01.zw).rgb;
		float v = TK(2, M.tex.z, uv23.zw * M.scale23.xy).g;
		vec3 gg = fm3_grain(g.rgb);
		a = MODE == 11 ? mix(g.a * M.tint0.rgb, (gg + M.tint1.rgb) * c, v) : gg * M.tint0.rgb + v * c * (gg + M.tint1.rgb - gg * M.tint0.rgb);
		spec_mask = g.a;
		spec_skid = MODE == 11 ? c.g * v : v;
	} else if (MODE == 10) {
		// road_3clr_blnd_2 (disassembled): grain * M.tint0.rgb + v * (grain + M.tint1.rgb - grain * M.tint0.rgb), v = t1.rgb * t1.a
		vec3 g = fm3_grain(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb);
		vec4 t1 = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		a = g * M.tint0.rgb + t1.rgb * t1.a * (g + M.tint1.rgb - g * M.tint0.rgb);
		spec_mask = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).a;
		spec_skid = t1.r * t1.a;
	} else if (MODE == 9) {
		// three layers by a value texture (terr_blnd_spec_norm_5, disassembled): lerp(lerp(A, B, v.g), C, v.b) * v.r * M.tint0.rgb
		vec3 v = TK(2, M.tex.z, uv23.zw).rgb;
		vec4 la = mix(mix(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), TK(1, M.tex.y, uv23.xy * M.scale01.zw), v.g), TK(3, M.tex.w, UV * M.scale23.xy), v.b);
		a = la.rgb * v.r * M.tint0.rgb;
		la_ = la.a;
	} else if (MODE == 32) {
		// rdedg_blnd_diff_spec_decal_high_6 / _low_6 (LeMans' striped shoulders, disassembled): rot4 = the road's scale, 1 = low
		bool lo = M.rot4.y > 0.5;
		vec3 rd = TB(M.tex.x, vec2(v_wpos.x, -v_wpos.z) * M.rot4.x, fm3_bi(M.bias.x, 0)).rgb;
		vec2 u0 = UV * M.scale01.xy, u1 = uv23.xy * M.scale01.zw;
		vec4 dc = TK(3, M.tex.w, lo ? u0 : u1);
		float v = TK(2, M.tex.z, uv23.zw).r;
		a = mix(TK(1, M.tex.y, lo ? u1 : u0).rgb * M.tint0.rgb, rd + M.tint1.rgb + (dc.rgb - rd) * dc.a, lo ? 1.0 - v : v);
	} else if (MODE == 31) {
		// road_blnd_diff_spec(_unlit)_3 and rdedg_blnd_diff_spec_bump_4 (disassembled): rot4 = the asphalt's scale, the bump's v scale, its
		// world scale, 0 the road / 1 its edge / 2 without the sun's angle
		vec2 xz = vec2(v_wpos.x, -v_wpos.z);
		bool ed = M.rot4.w > 0.5 && M.rot4.w < 1.5;
		vec4 rd = TB(M.tex.x, xz * M.rot4.x, M.bias.z + fm3_bi(M.bias.x, 0));
		vec4 sk = TK(1, M.tex.y, uv23.xy);
		vec4 b1 = TK(2, M.tex.z, (ed ? uv23.zw : UV) * vec2(1.0, M.rot4.y));
		float m = 1.0 - (1.0 - TK(2, M.tex.z, xz * M.rot4.z).g) * sk.a;
		float e = ed ? b1.r : 1.0;
		m *= ed ? b1.a : 1.0 - (1.0 - b1.a) * sk.a;
		vec3 g = (rd.rgb + M.tint0.rgb) * m * e * e * e;
		a = g * mix(M.tint1.rgb, vec3(1.0), sk.rgb);
		float ks = mix(V.road_spec.x, V.road_spec.y, rd.a * m) + clamp(mix(V.road_spec.w, V.road_spec.z, sk.r), 0.0, 1.0);
		float pw = mix(V.road_gloss.x, V.road_gloss.y, ks);
		if (ed) {
			vec4 sh = TK(3, M.tex.w, UV * M.scale01.xy);
			a = mix(sh.rgb * b1.a, a, e);
			ks = mix(M.add0.x * sh.a * b1.a * b1.a, ks, e);
			pw = mix(M.add0.y, pw, e);
		}
		vec3 N = normalize(NORMAL);
		vec3 L = normalize(V.sun_dir.xyz);
		float nl = M.rot4.w > 1.5 ? 1.0 : mix(1.0, dot(N, L), e);
		float gate = clamp((TB(M.tex_b.y, UV2, M.bias.y).r - V.road_gloss.z) / max(V.road_gloss.w - V.road_gloss.z, 1e-4), 0.0, 1.0);
		float nh = clamp(dot(N, normalize(VIEW + L)), 0.0, 1.0);
		late_ = vec3(nl * max(ks * gate, 0.0) * pow(max(nh, 1e-6), max(pw, 0.01)) * (V.sun_dir.w > 0.5 ? 1.0 : 0.0));
		a *= nl;
	} else if (MODE == 30) {
		// rdedg_blnd_diff_spec_ovly_blur_4 (CrownJewel's road edges, disassembled): the shoulder, the road's grain and overlay over it
		vec3 g = TK(3, M.tex.w, vec2(v_wpos.x, -v_wpos.z) * M.rot4.x).rgb;
		vec4 o = TK(1, M.tex.y, uv23.xy);
		a = mix(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb, mix(g * M.tint0.rgb, g + M.tint1.rgb, o.a) * o.rgb, TK(2, M.tex.z, uv23.zw).rgb);
	} else if (MODE == 29) {
		// the reflective shaders (fm3_families.reflective): rot4 = gain, glow, the alpha's floor, kind
		vec4 S = TK(0, M.tex.x, UV * M.scale01.xy), D = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		vec3 C = fm3_cube(M.tex.z, reflect(-VIEW, NORMAL));
		refl_s_ = S.r;
		vec3 R = C * (M.tint0.x * S.a);
		alpha_v = mix(M.rot4.z, 1.0, D.a);
		if (M.rot4.w < 0.5 || M.rot4.w > 2.5) {
			a = (D.rgb * (1.0 + M.rot4.y * D.a) + R) * M.rot4.x;
			if (M.rot4.w > 2.5) {
				alpha_v = mix(M.rot4.z, 1.0, TK(1, M.tex_b.x, uv23.xy * M.scale23.xy).a);
			}
		} else if (M.rot4.w < 1.5) {
			a = D.rgb * (R + mix(D.rgb, M.tint1.rgb, TK(1, M.tex_b.x, uv23.xy).r)) * M.rot4.x;
		} else {
			a = D.rgb;
			late_ = C * S.a;
		}
	} else if (MODE == 28) {
		// terr_blnd_spec_4 (disassembled): lerp(A x B.a, C, V), each channel by its own
		vec4 la = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), lc = TK(3, M.tex.w, UV * M.scale23.xy);
		vec3 v = TK(2, M.tex.z, uv23.zw).rgb;
		a = mix(la.rgb * TK(1, M.tex.y, uv23.xy * M.scale01.zw).r, lc.rgb, v);  // (its alpha: a one-channel texture, grey here)
		la_ = mix(la.a, lc.a, v.r);
	} else if (MODE == 8) {
		// overlay blend (road_diff_spec_ovly_2, disassembled): t1 < 0.5 ? 2 t0 t1 : 1 - 2 (1 - t0)(1 - t1)
		vec3 t0 = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
		vec3 t1 = TK(1, M.tex.y, uv23.xy * M.scale01.zw).rgb;
		a = mix(2.0 * t0 * t1, 1.0 - 2.0 * (1.0 - t0) * (1.0 - t1), step(0.5, t1));
		spec_mask = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).a;
		spec_skid = t1.r;  // (not in two of its shaders: tint2.z 9)
	} else if (MODE == 7) {
		a = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb;
	} else if (MODE == 6) {
		vec4 k0_ = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0));
		vec4 k1_ = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		a = k0_.rgb * mix(M.tint0.rgb, vec3(1.0), k1_.g);
		curb_spec = vec2(k0_.a, k1_.r);
	} else if (MODE == 5) {
		vec4 la = mix(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), TK(1, M.tex.y, uv23.xy * M.scale01.zw), TK(2, M.tex.z, uv23.zw).r);
		a = la.rgb;
		la_ = la.a;
	} else {
		vec3 grain = vec3(dot(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb, vec3(0.299, 0.587, 0.114))) / max(M.add0.w, 0.05);  // (luminance: the game's asphalt is neutral grey)
		vec4 s = TK(1, M.tex.y, uv23.xy * M.scale01.zw);
		if (MODE == 2) {
			a = s.rgb * 0.34 * grain;
			spec_mask = TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).a;
			spec_skid = s.r;
		} else if (MODE == 4) {
			vec3 dirt = TK(2, M.tex.z, uv23.xy * M.scale23.xy).rgb;
			float m = TK(3, M.tex.w, uv23.zw).r;
			a = mix(dirt, s.rgb * 0.34 * grain, m);
		} else {
			a = mix(vec3(0.16) * grain, M.tint1.rgb * V.misc.x, s.a);
		}
	}
	vec3 light = ((M.tex_b.z & MF_LIGHTMAP) != 0u) ? mix(V.ambient.rgb, V.sun.rgb, TB(M.tex_b.y, UV2, M.bias.y).rgb) : vec3(V.misc.z);
	if (!((M.tex_b.z & MF_LIGHTMAP) != 0u) && (MODE == 13 || MODE == 14 || MODE == 17)) {
		light = V.sun.rgb;  // (road decals whose one-texel lightmap is missing from the file's atlas: fm3_track_export.py, 2026-12-03)
		if ((M.tex_b.z & MF_DLIGHT) != 0u) {
			// (2026-12-04) their light from the shade map under them (the exporter's COLOR_0: the lightmap value of the
			// surface below, as the game fills their texel at load), not the full light: dark lines in the shade
			light = mix(V.ambient.rgb, V.sun.rgb, COLOR.rgb);
		}
	}
	if (MODE == 9 && M.tint0.w > 0.0) {
		// (2026-12-01) the terrain's normal map (tex4, at UV x M.tint1.w) lights it as the game's in-race shader does:
		// light x (1 + k (N_map.L - N.L)); the tangent frame from screen derivatives (no tangents in the scene)
		vec2 nuv = UV * M.tint1.w;
		vec2 nt = TB(M.tex_b.x, nuv, 0.0).rg * 2.0 - 1.0;
		nt *= V.misc2.xy;
		vec3 nn = vec3(nt, sqrt(max(1.0 - dot(nt, nt), 0.0)));
		vec3 N0 = normalize(NORMAL);
		vec3 dp1 = dFdx(v_wpos), dp2 = dFdy(v_wpos);
		vec2 du1 = dFdx(nuv), du2 = dFdy(nuv);
		vec3 dp2p = cross(dp2, N0), dp1p = cross(N0, dp1);
		vec3 Tt = dp2p * du1.x + dp1p * du2.x;
		vec3 Bt = dp2p * du1.y + dp1p * du2.y;
		float im = inversesqrt(max(max(dot(Tt, Tt), dot(Bt, Bt)), 1e-12));
		vec3 Nm = normalize(Tt * im * nn.x + Bt * im * nn.y + N0 * nn.z);
		vec3 Lv = normalize(V.sun_dir.xyz);
		light *= max(1.0 + M.tint0.w * (dot(Nm, Lv) - dot(N0, Lv)), 0.0);
	}
	light = shade_light(light);
	vec3 c = a * light + late_ * (MODE == 29 ? 1.0 : g_sh);
	vec3 c_lit = c;
#ifndef NO_HIGHLIGHT
	if (MODE == 29) {
		if (M.tint2.z > 2.5 && V.sun_dir.w > 0.5 && (M.tex_b.z & MF_LIGHTMAP) != 0u) {
			c += sun_highlight2(M, refl_s_, M.add0.xy, TB(M.tex_b.y, UV2, M.bias.y).r, NORMAL, VIEW);
		}
	} else if (MODE != 19 && M.tint2.z > 4.5 && M.tint2.z < 8.5 && V.sun_dir.w > 0.5 && (M.tex_b.z & (MF_LIGHTMAP | MF_DLIGHT)) != 0u) {
		// with the track's road settings (fm3_spec.highlight_road): the lines, the skidded shoulders, the road's edges
		float k, p = M.tint2.y;
		if (M.tint2.z < 6.5) {
			float s = M.tint2.z > 5.5 ? la_ : (M.add0.y < 0.5 ? f0_.r : (M.add0.y < 1.5 ? f0_.a : TK(3, M.tex.w, UV * M.scale23.zw).r));
			k = M.tint2.x * s + clamp(mix(V.road_spec.w, V.road_spec.z, M.add0.z < 0.5 ? f1_.r : f1_.a), 0.0, 1.0);
			p += M.add0.x * k;
		} else {
			bool low = M.tint2.z < 7.5;  // (the road's layer: the first below the mask, or the second)
			float r = mix(V.road_spec.x, V.road_spec.y, low ? f0_.y : f0_.z) + clamp(V.road_spec.z, 0.0, 1.0);
			float m = low ? f0_.x : 1.0 - f0_.x;
			k = mix(r, M.tint2.x * (low ? f0_.z : f0_.y), m);
			p = mix(mix(V.road_gloss.x, V.road_gloss.y, r), p, m);
		}
		float lm = (M.tex_b.z & MF_LIGHTMAP) != 0u ? TB(M.tex_b.y, UV2, M.bias.y).r : COLOR.r;
		k *= clamp((lm - V.road_gloss.z) / max(V.road_gloss.w - V.road_gloss.z, 1e-4), 0.0, 1.0);
		float nh = dot(NORMAL, normalize(VIEW + normalize(V.sun_dir.xyz)));
		c += vec3(nh > 0.0 && k > 0.0 ? k * pow(min(nh, 1.0), max(p, 1.0)) : 0.0);
	} else if (MODE != 19 && M.tint2.z > 2.5 && M.tint2.z < 4.5 && V.sun_dir.w > 0.5 && (M.tex_b.z & MF_LIGHTMAP) != 0u) {
		bool mix_ = M.tint2.z < 3.5;
		c += sun_highlight2(M, mix_ ? la_ : TK(3, M.tex.w, UV * M.scale23.zw).r, mix_ ? vec2(0.0) : M.add0.xy, TB(M.tex_b.y, UV2, M.bias.y).r, NORMAL, VIEW);
	} else if (MODE == 15 && M.tint2.z > 1.5 && V.sun_dir.w > 0.5 && (M.tex_b.z & MF_LIGHTMAP) != 0u) {
		c += sun_highlight(M, TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)), TB(M.tex_b.y, UV2, M.bias.y).r, NORMAL, VIEW);
	}
	c = c_lit + (c - c_lit) * g_sh;
#endif
	if ((V.sun_dir.w > 0.5) && spec_mask >= 0.0 && ((M.tex_b.z & MF_LIGHTMAP) != 0u) && 0 == 1) {
		spec_mask = 0.0;
	} else if ((V.sun_dir.w > 0.5) && spec_mask >= 0.0 && ((M.tex_b.z & MF_LIGHTMAP) != 0u) && 0 == 2) {
		spec_mask = dot(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).rgb, vec3(0.299, 0.587, 0.114));
	}
	if ((V.sun_dir.w > 0.5) && spec_mask >= 0.0 && ((M.tex_b.z & MF_LIGHTMAP) != 0u)) {
		// (2026-12-04, the road's ps bd874dc8 in ReGPU's HLSL: the skid term is saturated, lerp(RoadSkid2, RoadSkid,
		// skid) in 0..1: MapleValley's RoadSkid2 2.01 put ours at 2 where the game's stops at 1, its glare; FM3_SKID_SAT=0
		// = unclamped as before)
		float skid_t = M.tint2.z > 8.5 && MODE != 19 ? 0.0 : mix(V.road_spec.w, V.road_spec.z, spec_skid);
		float m = mix(V.road_spec.x, V.road_spec.y, spec_mask) + ((V.env_horizon.w > 0.5) ? clamp(skid_t, 0.0, 1.0) : skid_t);
		float gate = max(0.0, (TB(M.tex_b.y, UV2, M.bias.y).r - V.road_gloss.z) / max(V.road_gloss.w - V.road_gloss.z, 1e-4));
		if ((V.env_zenith.w > 0.5)) {
			gate = min(gate, 1.0);
		}
		vec3 l = normalize(V.sun_dir.xyz);
		vec3 h = normalize(VIEW + l);
		float nh = max(dot(normalize(NORMAL), h), 0.0);
		c += g_sh * vec3(max(m, 0.0) * gate * pow(nh, max(mix(V.road_gloss.x, V.road_gloss.y, m), 1.0)));
	}
#ifndef NO_CURB_SPEC
	if (MODE == 6 && curb_spec.x >= 0.0 && V.sun_dir.w > 0.5 && (M.tex_b.z & MF_LIGHTMAP) != 0u) {
		// (2026-12-16, SHLDR_ROAD_BLND_SPEC_3.fxobj disassembled: CrownJewel's kerbs) the sun's highlight R.L ^ P[1].z (10 on every kerb;
		// tint1.x when the export carries it) x (the scratches + saturate(lerp(RoadSkid2, RoadSkid, value.r))) x the road's lightmap gate:
		// the game's dark kerb blocks look scratched grey, ours were black. NO_CURB_SPEC: none, as before
		float m = curb_spec.x + clamp(mix(V.road_spec.w, V.road_spec.z, curb_spec.y), 0.0, 1.0);
		float gate = clamp((TB(M.tex_b.y, UV2, M.bias.y).r - V.road_gloss.z) / max(V.road_gloss.w - V.road_gloss.z, 1e-4), 0.0, 1.0);
#ifdef CURB_PHONG
		float rl = max(dot(reflect(-VIEW, normalize(NORMAL)), normalize(V.sun_dir.xyz)), 0.0);
#else
		// (2026-12-16, the race variant disassembled: pow(saturate(N . normalize(view + sun)), P[1].z): the half vector, as the other
		// road highlights (sun_highlight); the reflected vector's lobe was ~4 x narrower: CrownJewel's dark kerb blocks stayed black)
		float rl = clamp(dot(normalize(NORMAL), normalize(VIEW + normalize(V.sun_dir.xyz))), 0.0, 1.0);
#endif
		c += g_sh * vec3(m * gate * pow(rl, M.tint1.x > 1.5 ? M.tint1.x : 10.0));
	}
#endif
	if (MODE == 7) {
		vec3 r = reflect(-VIEW, NORMAL);
		vec3 env = r.y > 0.0 ? mix(V.env_horizon.rgb, V.env_zenith.rgb, sqrt(r.y)) : mix(V.env_horizon.rgb, V.env_ground.rgb, sqrt(-r.y));
		float k = clamp(TB(M.tex.x, UV * M.scale01.xy, M.bias.z + fm3_bi(M.bias.x, 0)).a * M.tint0.x, 0.0, 1.0);
		float fres = 0.35 + 0.65 * pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
		c = mix(c, env, k * fres);  // reflective glazing replaces the base where the mask says so
	}
	if (CUT == 3) {
		g_alpha = clamp(alpha_v, 0.0, 1.0);
	} else if (CUT == 2 && MODE == 29) { // (windows: alpha to coverage with depth, as the game's: its picture shows the dots)
		g_alpha = clamp(alpha_v, 0.0, 1.0);
		if (g_alpha < 0.125) {
			discard;
		}
	}
	return c;
}

#ifdef SAMPLE_MASK
void write_mask() {
	// the covered samples set here: the card's own alpha to coverage dithers from pixel to pixel (dots of bright sky in dark trees)
	// (2026-12-14, the recomp's own steps: the alpha is stored in two bits (RB_COLOR_INFO format 3: 0, 1/3, 2/3, 1) before the GPU makes
	// coverage of it, dithered over four pixels: leaves from 0.5 up are nearly solid, and Sunset's footbridge, 0.58, covers 3 of 4 pixels.
	// Until then the alpha itself: thin trees on Maple Valley. COV_PLAIN: that)
	const int MASK[5] = int[](0, 8, 9, 11, 15);
#ifdef COV_PLAIN
	int m = MASK[int(g_alpha * 4.0 + 0.5)];
#else
	ivec2 q = ivec2(gl_FragCoord.xy) & 1;
	float lv = g_alpha < 1.0 / 6.0 ? 0.0 : (g_alpha < 0.5 ? 1.0 / 3.0 : (g_alpha < 5.0 / 6.0 ? 2.0 / 3.0 : 1.0));
	float di = q.x == 0 ? (q.y == 0 ? 0.875 : 0.375) : (q.y == 0 ? 0.125 : 0.625);
	int cnt = min(int(lv * 4.0 + di), 4);
	int m = lv <= 0.0 ? 0 : MASK[cnt];
#endif
	gl_SampleMask[0] = m | (m << 4);
	g_alpha = 1.0;
}
#endif

void main() {
#ifdef FLAT_COLOR
	o_color = vec4(0.2, 0.2, 0.2, 1.0);     // (test: what everything but the shading costs)
	return;
#endif
	Material M = materials[v_mat];
#ifdef SAMPLE_MASK
	if (DEPTH_CUT && MODE == 0) {   // (fm3_baked's alpha alone, as recipe() takes it, then the same samples)
		vec2 uv = v_uv.xy;
		if ((M.tex_b.z & MF_CLAMPV) != 0u) {
			float hv = 0.5 / float(textureSize(sampler2D(TX(M.tex.x), samp), 0).y);
			uv.y = clamp(uv.y, hv, 1.0 - hv);
		}
		vec4 t = TB(M.tex.x, uv, fm3_bi(M.bias.x, 0)) * M.color;
		cut_out(M, uv, t.a, normalize(V.cam.xyz - v_wpos));
		write_mask();
		o_color = vec4(0.0);
		return;
	}
#endif
	if (MODE == MODE_SKY) {     // fm3_sky.gdshader
		// (the panels' UVs are 0..1 to the edge: kept half a texel inside, or the repeating filter mixes in the other edge: a hairline
		// down the sky at every seam; half a texel of the mip it reads, 2026-12-12: between mips 0 and 1 the line was back)
		vec2 h = 0.5 * exp2(ceil(max(textureQueryLod(sampler2D(TX(M.tex.x), samp), v_uv.xy).x, 0.0))) / vec2(textureSize(sampler2D(TX(M.tex.x), samp), 0));
		vec4 t = TB(M.tex.x, clamp(v_uv.xy, h, 1.0 - h), 0.0);
		vec3 s = max(t.rgb * (M.tint0.x + M.tint0.y * t.a), vec3(0.0));
		o_color = vec4(mix(s / 12.92, pow((s + 0.055) / 1.055, vec3(2.4)), step(0.04045, s)) * V.cam.w, 1.0);
		return;
	}
	vec3 n = normalize(v_nrm);
	if (TWO_SIDED && !gl_FrontFacing) {
		n = -n;
	}
	if (CAR_SHADOW) {
		g_sh = car_shadow();
	}
	vec3 c = recipe(M, v_uv.xy, v_luv, v_uv23, v_col, n, normalize(V.cam.xyz - v_wpos));
	c = to_linear(fm3_fog(c));
	if (CAR_SHADOW && V.shadow_tint.r < 0.0) {
		c *= vec3(1.0 - V.sun.w + V.sun.w * g_sh);
	}
#ifdef SAMPLE_MASK
	if (CUT == 2) {
		write_mask();
	}
#endif
	o_color = vec4(c * V.cam.w, g_alpha);
	if (V.shadow_px.w > 0.5) {
		o_color.rgb = fract(vec3(v_mat) * vec3(0.137, 0.311, 0.721)) * 0.6 + 0.2;  // (debug: the materials)
	}
}
