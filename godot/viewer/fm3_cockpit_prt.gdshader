// The cockpit's plain surfaces (world_view.gd _cockpit_material): FM3 lights its cabin by a hemisphere of its own,
// TrackSettings SHCockpitTop (0.3 grey) fading to SHCockpitBottom (0) by the surface's facing, no directional light
// (SHCockpitDir 0) and little specular (CockpitSpecularAmount 0.09). Godot's sun and sky reflection gave a blue-tinted,
// sun-lit dash; a top-only directional light left every vertical face black. Fitted on the live CR-X in-car view (the
// game's SH numbers do not carry over as they are: the baked brightness in COLOR is most of the cabin's light):
// top 1, bottom 0.05 -> dash top 19 (game 19), roof liner 17 (16), the vertical faces too dark (A-pillar 3 vs 13);
// in-car 17.5 / 17.9 / 17.3 (sun + sky reflection: 17.4 / 17.8 / 18.6, the dash blue-tinted; flat 23.5; a smoothstep
// hemisphere 17.9 / 18.3 / 17.7).
// The game's own cockpit light (2026-11-27; LIVE.md "The cockpit's light"; its vertex shader 6190a07aa58ac0a9 and pixel
// shader 3bb8846d34e89025 with their constants captured in the CR-X's in-car view): each vertex's baked SH transfer T
// (4 terms, fm3_carbin.sh_transfer) against two SH lights in car space: the cockpit hemisphere (TrackSettings
// SHCockpitTop / Bottom: 5.3174 x (top + bottom) / 2 on T0, -1.535 x (top - bottom) x v(up)) and the sun
// (1.18 x T0 - 2.04 x v(sun), x 1.5 x the track's SHDir colour), v(d) = T1 d.y - T2 d.z + T3 d.x, each clamped at 0;
// colour = the material's colour x (ambient + direct), in gamma space. The vertices carry T0 / T1 in UV2 (env_sh) and
// T2 / T3 in COLOR.rg (+ 0.5, alpha 0.5 = such a vertex; fm3_car_library.py); cars built before keep the old light.
// Opt-in (FM3_COCKPIT_PRT=1): the light is right, the materials' colours are not yet the game's (the CR-X roof liner and
// A-pillar are one untextured 0.24 grey draw in the game; ours: a bright headliner texture, a 0.015 'black').
// fm3_cockpit_prt.gdshader: the same, lit by Godot's sun for its shadow (2026-11-27 ~21:10): in the game the cabin's
// sun term goes through its shadow map (the headliner / dash pixel shader 1074f157fdbf9db8 samples it), so the roof
// stays dark while the dash under the windscreen is sunlit. That shader's sun term is saturate(n.l) through the shadow
// map, not the transfer's (every interior subset's transfer reads as lit from above, the downward headliner too): here
// the vertex transfer's ambient + SHDir x 1.5 x sun_k x n.l x the sun's ATTENUATION.
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec4 albedo_color = vec4(1.0);  // (gamma space, as the glTF material's colour)
uniform bool use_vcol = false;  // the baked brightness (COLOR_0, already linear)
uniform vec3 sky_top = vec3(1.0);
uniform vec3 sky_bottom = vec3(0.05);
uniform float gain = 1.0;
uniform float alpha_cut = -1.0;
uniform bool prt_on = false;
uniform vec3 sh_top = vec3(0.3);
uniform vec3 sh_bottom = vec3(0.0);
uniform vec3 sun_world = vec3(0.0, 1.0, 0.0);  // (towards the sun, world space)
uniform vec3 dir_color = vec3(0.78, 0.76, 0.73);  // (the track's SHDir)
uniform float dir_scale = 1.5;
uniform vec3 sh_dir = vec3(0.0);  // (SHCockpitDir: a third light, fixed to the car; 8 tracks have one)
uniform vec3 sh_dir_to = vec3(0.0, 0.0, 1.0);  // (towards it, car space)
uniform float prt_k = 1.0;  // (the material's colour against ours: tests)
uniform float sun_k = 1.0;
uniform bool no_att = false;  // (mode 3's sun without Godot's shadow map, the track gate alone: world_view sets it, FM3_COCKPIT_NO_ATT=0 off)
uniform float prt_sun_lin = -2.04;  // (the vertex transfer's sun lobe, linear term; FM3_PRT_SUN_LIN: tests of its sign)
// mode 2 (FM3_COCKPIT_PRT=2, ~22:40): the dash / headliner pixel shader 1074f157fdbf9db8 as decoded (LIVE.md "The
// cockpit's light"): colour = 2 tex (0.5 L + 0.5 max(SHDir h, 0.5)), L = the vertex SH light + 1.5 SHDir n.l vis,
// h = (0.5 n.l + 0.5)^2, vis = max(shadow, 0.25) (its specular left out); tex_k = the texture's scale in the game's
// fetch (fitted, unknown)
uniform int mode = 1;
uniform bool flat_prt = false;  // (the game's flat roof liner, as in fm3_cockpit.gdshader)
uniform vec3 flat_color = vec3(0.24);
uniform float tex_k = 0.25;
// mode 6 (2026-12-12, the default with FM3Cabin; STATIC-WORLD.md "The sun in the cabin"): the cabin's pixel shaders as the
// game has them (ReGPU's HLSL of 09716012 plain, c57d2035 bump, 1074f157 gauge faces and needles, 5741ce5e plastic), each
// material with its own ShaderSettings values (out/cars/cabin.json), the sun through the cabin's own shadow map
// (world_view.gd _cabin_update): depth and depth squared, tested with Chebyshev's bound, on the faces turned to the sun only
global uniform mat4 fm3_cabin_m;  // (world -> the map's uv and depth; [3].w 0 = no map)
global uniform sampler2D fm3_cabin_map : filter_linear, repeat_disable;
uniform int kind = 0;  // 0 plain, 1 bump (its highlight is not shadowed), 2 gauge face / needle / plastic, 3 flat roof liner, 4 mottled
uniform vec4 spec = vec4(0.0, 1.0, 0.0, 1.0);  // CockpitSpecularAmount, Power, Amount2, Power2
uniform float ms = 0.25;  // MinShadowValue
uniform vec3 gauge = vec3(0.0, 0.0, 1.0);  // MinDiffuse, UseDiffuseInsteadOfSH, GaugeEmissiveScale (the plastics: CockpitPlasticPaintScale)
// the bump parts' second highlight on the normal of their map (2026-12-13, c57d2035: the light and the first highlight keep the
// smooth one; tools/fm3_car_bump.py): CockpitNormalScale, CockpitBumpScale, CockpitBumpBias (the map's mip bias), 1 = on
uniform vec4 bump = vec4(1.0, 0.2, -1.0, 0.0);
uniform sampler2D nrm_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
varying vec2 v_buv;
varying vec3 v_nb;
// the driver's arms (2026-12-13; Media/Shaders/DriverHands, ReGPU's HLSL of d9ffc007, 51168794, 386338ae with their constants):
// 1 the sleeves' and fingers' fabric, 2 the gloves' suede, 3 their red piping; nrm_tex the arms' own normal map (its alpha: creases),
// nrm_b the cloth's. No track colours in them, the sun's direction only
uniform int glove = 0;
uniform sampler2D nrm_b : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
varying vec2 v_gl;
uniform int dbg = 0;  // (tests, live_track.ps1 -Cabin: 1 the light x 2, 2 the highlight x 4, 3 the texture x 4, 4 / 5 the transfer's terms)
varying vec4 v_t;
varying vec3 v_fw;
varying vec3 v_sm;
varying vec3 prt_light;
varying vec3 prt_sun;
varying vec3 alb_g;
varying float prt_use;

vec3 to_linear(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

vec3 to_gamma(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
}

const float SH_DC = 5.3174;
const float SH_LIN = -1.535;

// the shadow factor of the sun on a face with this n.l, before the track's own light (0 .. 1)
float cabin_vis(float ndl) {
	float w = clamp(ndl * 0.5 + 0.5, 0.0, 1.0);
	w *= w;
	float s = w * w * (3.0 - 2.0 * w);
	float vis = 1.0;
	if (fm3_cabin_m[3].w > 0.5 && all(greaterThan(v_sm, vec3(0.0))) && all(lessThan(v_sm, vec3(1.0)))) {
		vec2 t = 0.5 / vec2(textureSize(fm3_cabin_map, 0));
		vec2 e = 0.25 * (textureLod(fm3_cabin_map, v_sm.xy + t, 0.0).rg + textureLod(fm3_cabin_map, v_sm.xy - t, 0.0).rg
			+ textureLod(fm3_cabin_map, v_sm.xy + vec2(t.x, -t.y), 0.0).rg + textureLod(fm3_cabin_map, v_sm.xy + vec2(-t.x, t.y), 0.0).rg);
		float d = v_sm.z - e.x;
		if (d > 0.0) {
			float v = e.y - e.x * e.x + 0.001;
			float p = v / (v + d * d);
			vis = 1.0 - s * (1.0 - p * p);
		}
	}
	float lo = 0.65 * s + 0.25;
	float x = clamp((vis - lo) / (1.0 - lo), 0.0, 1.0);
	return x * x * (3.0 - 2.0 * x);
}

// (2026-12-12) the car's own axes in this instance's vertices: a merged body (world_view.gd _bmerge) holds its parts placed as
// the car stood when they were merged, its matrix only turns them from there; without this the vertices' transfer (car
// space) took the sun as if the car still faced as the world's axes: a sun from behind on a car turned around
instance uniform vec4 prt_rest : instance_index(1) = vec4(0.0, 0.0, 0.0, 1.0);

mat3 quat_mat(vec4 q) {
	vec3 a = q.xyz * 2.0;
	return mat3(
		vec3(1.0 - q.y * a.y - q.z * a.z, q.x * a.y + q.w * a.z, q.x * a.z - q.w * a.y),
		vec3(q.x * a.y - q.w * a.z, 1.0 - q.x * a.x - q.z * a.z, q.y * a.z + q.w * a.x),
		vec3(q.x * a.z + q.w * a.y, q.y * a.z - q.w * a.x, 1.0 - q.x * a.x - q.y * a.y));
}

void vertex() {
	prt_use = 0.0;
	v_buv = CUSTOM0.xy;
	if (mode == 6) {
		v_sm = (fm3_cabin_m * vec4((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz, 1.0)).xyz;
	}
	if ((prt_on || flat_prt) && COLOR.a < 0.75) {
		float t0 = (UV2.x + UV2.y) / SH_DC;
		float t1 = (UV2.x - UV2.y) / (2.0 * SH_LIN);
		float t2 = COLOR.r - 0.5;
		float t3 = COLOR.g - 0.5;
		mat3 inv = inverse(mat3(MODEL_MATRIX) * quat_mat(prt_rest));
		vec3 up = normalize(inv * vec3(0.0, 1.0, 0.0));
		vec3 sn = normalize(inv * sun_world);
		float vu = t1 * up.y - t2 * up.z + t3 * up.x;
		float vs = t1 * sn.y - t2 * sn.z + t3 * sn.x;
		float vd = t1 * sh_dir_to.y - t2 * sh_dir_to.z + t3 * sh_dir_to.x;
		vec3 amb = max(0.5 * SH_DC * (sh_top + sh_bottom) * t0 + SH_LIN * (sh_top - sh_bottom) * vu + sh_dir * (1.18 * t0 - 2.04 * vd), vec3(0.0));
		float dir = max(1.18 * t0 + prt_sun_lin * vs, 0.0);
		v_t = vec4(t0, t1, t2, t3);
		v_fw = normalize(mat3(MODEL_MATRIX) * quat_mat(prt_rest) * vec3(0.0, 0.0, 1.0));
		prt_light = amb;
		prt_sun = dir_scale * dir_color * dir;
		prt_use = 1.0;
	}
}

// the track's light under this car (world_view.gd _shade_update from <scene>_shade.bin, 2026-12-01): the game's
// trackLightmapSampler smoothstep (TrackLightMapParams), min'ed with the shadow on the sun term; 1 = in the open
instance uniform float track_shade : instance_index(0) = 1.0;
uniform float shade_floor = 0.35;  // (the parts without vertex light in full shade, against the open)
// (2026-12-01) the shade per pixel for the player's car, as the game samples its track lightmap at each pixel's own
// position: a window of the scene's shade map around the car (world_view.gd _shade_px_update); off (z = 0): track_shade
global uniform sampler2D fm3_shade_tex : filter_linear, repeat_disable, hint_default_white;
global uniform vec4 fm3_shade_win;  // window origin x / z (scene metres), 1 / size, 0 = off
global uniform vec2 fm3_shade_dl;  // TrackLightMapParams DarkPoint / LightPoint
varying float v_ts;
// (2026-12-04 night) the cabin parts without the vertex light (leather, rubber: no transfer data in our decode) take the
// sun as the game's cabin shader 09716012 gives it: SHDir x CockpitDirectionalScalar x n.l x the track lightmap's gate
// (RoadAtlanta's sunlit leather 80 in the game, ours 57 with the sky light alone). 0 off, 1 n.l, 2 wrapped (half-Lambert
// squared). world_view sets it on the cabin's parts, not the driver's arms
uniform int noprt_sun = 0;
// (2026-12-04 night) the cabin shader's sun factor is min(shadow, max(the track lightmap's gate, MinShadowValue)): the
// game's car shader settings (Media/Cars/ShaderSettings/Normal.xml MinShadowValue 0.25; the in-car capture's pc180):
// in full track shade the cabin still takes a quarter of the sun (RoadAtlanta under its start bridge: the game's cabin
// ~1.5x ours with the gate alone). Opt-in, FM3_COCKPIT_MINSHADOW=0.25: without the car's own shadow (the game's shadow
// map holds the car) it over-lights the plastic: in-car RoadAtlanta 15.1 -> 16.5 (LIVE.md 2026-12-04 night)
uniform float min_shadow = 0.0;
// (2026-12-05) the bump-mapped cabin parts' pixel shader (c57d2035, ReGPU HLSL): their sun also takes a facing term,
// min(gate, max(F, MinShadowValue 0.25)), F = (0.65 smoothstep(((n.l + 1) / 2)^2))^2, at most 0.42: faces
// turned from the sun darken (Sebring's sunlit bump leather: game 41, ours 71). Opt-in, FM3_BUMP_NL=1: as decoded it
// darkens every bump part far too much (Sebring bump plastic 80 -> 34, the game's 74; in-car 15.6 -> 16.9, RoadAtlanta
// 20.5 -> 22.1): the vertex sun transfer it multiplies is not ours
uniform bool bump_nl = false;
uniform float noprt_ts = -1.0;  // (tests, FM3_NOPRT_SUN_TS: the track gate replaced by this value)
varying vec3 alb_sun;

float fm3_shade_px(vec3 wp) {
	if (fm3_shade_win.z <= 0.0) {
		return track_shade;
	}
	vec2 uv = (wp.xz - fm3_shade_win.xy) * fm3_shade_win.z;
	if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
		return track_shade;
	}
	return smoothstep(fm3_shade_dl.x, fm3_shade_dl.y, texture(fm3_shade_tex, uv).r);
}
uniform int cull = 0;  // (0 both faces, as the cockpit; 1 front faces only: the driver, world_view.gd _attach_driver; 2 back only)

void fragment() {
	if ((cull == 1 && !FRONT_FACING) || (cull == 2 && FRONT_FACING)) {
		discard;  // (the driver's arms: the in-car camera sits inside its shoulders)
	}
	v_ts = fm3_shade_px((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	v_nb = NORMAL;
	if (glove > 0 && glove < 4) {
		vec3 dx = dFdx(VERTEX), dy = dFdy(VERTEX);
		vec2 ux = dFdx(UV), uy = dFdy(UV);
		vec3 px = cross(dy, NORMAL), py = cross(NORMAL, dx);
		vec3 T = px * ux.x + py * uy.x, B = px * ux.y + py * uy.y;
		float k = inversesqrt(max(max(dot(T, T), dot(B, B)), 1e-20));
		T *= k;
		B *= k;
		vec4 A = texture(nrm_tex, UV, -0.5), D = texture(nrm_b, glove == 3 ? UV2 : UV * (glove == 1 ? 33.76 : 30.0), -0.5);
		vec3 a_ = A.xyz * 2.0 - 1.0, d_ = D.xyz * 2.0 - 1.0;
		if (glove == 1) {
			v_nb = normalize(normalize(NORMAL * d_.z + T * (1.65 * d_.x) + B * (1.65 * d_.y)) + normalize(NORMAL * a_.z + T * (1.63 * a_.x) - B * (1.63 * a_.y)));
		} else {
			vec2 f = glove == 2 ? vec2(1.5, 4.0) : vec2(1.67, 1.5);
			v_nb = normalize(NORMAL * (d_.z + a_.z) + T * (f.x * d_.x + f.y * a_.x) - B * (f.x * d_.y + f.y * a_.y));
		}
		v_gl = vec2(A.a, D.a);
	}
	if (bump.w > 0.5) {
		vec2 uv = v_buv * bump.x;
		vec2 b = (texture(nrm_tex, uv, bump.z).rg * 2.0 - 1.0) * bump.y;
		vec3 dx = dFdx(VERTEX), dy = dFdy(VERTEX);
		vec2 ux = dFdx(uv), uy = dFdy(uv);
		vec3 px = cross(dy, NORMAL), py = cross(NORMAL, dx);
		vec3 T = px * ux.x + py * uy.x, B = px * ux.y + py * uy.y;
		float l = max(dot(T, T), dot(B, B));
		if (l > 1e-20) {
			float k = inversesqrt(l);
			v_nb = normalize(NORMAL * sqrt(max(1.0 - dot(b, b), 0.0)) + T * (k * b.x) + B * (k * b.y));
		}
	}
	vec4 t = texture(albedo_tex, UV);
	if (alpha_cut >= 0.0 && t.a * albedo_color.a < alpha_cut) {
		discard;
	}
	vec3 a = t.rgb * to_linear(albedo_color.rgb);
	alb_g = to_gamma(a) * prt_k;
	if (prt_use < 0.5) {
		if (use_vcol) {
			a *= COLOR.a < 0.75 ? vec3(COLOR.b) : COLOR.rgb;
		}
		float up = (INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).y * 0.5 + 0.5;
		alb_g = to_gamma(a * mix(sky_bottom, sky_top, up) * gain);  // (cars built before: the old light, unlit by the sun)
		alb_sun = to_gamma(a) * prt_k;
		// (2026-12-01) these parts without the vertex light (the first-person arms): the track's shade under the car;
		// the CR-X's gloves under RoadAtlanta's start bridge 17 in the game (0.35 of CrownJewel's sunlit grid, 48), ours 55
		alb_g *= mix(shade_floor, 1.0, v_ts);
	}
	if (glove == 4) {
		alb_g = to_gamma(t.rgb);
	}
	ALBEDO = vec3(1.0);
	//ALPHA
}

void light() {
	if (LIGHT_IS_DIRECTIONAL && glove > 0) {
		float nl = dot(v_nb, LIGHT);
		float w = glove == 1 ? clamp(pow(clamp(nl * 0.5 + 0.5, 0.0, 1.0), 2.0), 0.0, 1.0) : clamp(nl, 0.0, 1.0);
		float vis = 1.0;
		if (fm3_cabin_m[3].w > 0.5 && all(greaterThan(v_sm, vec3(0.0))) && all(lessThan(v_sm, vec3(1.0)))) {
			vec2 t = 0.5 / vec2(textureSize(fm3_cabin_map, 0));
			vec2 e = 0.25 * (textureLod(fm3_cabin_map, v_sm.xy + t, 0.0).rg + textureLod(fm3_cabin_map, v_sm.xy - t, 0.0).rg
				+ textureLod(fm3_cabin_map, v_sm.xy + vec2(t.x, -t.y), 0.0).rg + textureLod(fm3_cabin_map, v_sm.xy + vec2(-t.x, t.y), 0.0).rg);
			float d = v_sm.z - e.x;
			if (d > 0.0) {
				float v = e.y - e.x * e.x + 0.001;
				float p = v / (v + d * d);
				vis = 1.0 - w * (1.0 - p * p * p * p);
			}
		}
		float g = max(min(v_ts, vis), 0.25);
		float hs = pow(clamp(dot(v_nb, normalize(VIEW + LIGHT)), 1e-4, 1.0), glove == 1 ? 15.0 : (glove == 4 ? 20.0 : 10.72));
		vec3 c;
		if (glove == 1) {
			c = vec3(0.55 * 0.1 + (w * 0.55 + hs * 0.05098) * 0.9 * g);
		} else if (glove == 2) {
			c = vec3(0.345098 * v_gl.y * (0.1 + v_gl.x * (2.0 - clamp(dot(v_nb, VIEW), 0.0, 1.0)) * w * g));
		} else if (glove == 4) { // (the logo, ps 0d59116ec420c1ec: pc116 0.5, pc117 0.8, pc45 0.4, pc44 20)
			c = alb_g * 0.5 + (w * alb_g + hs * 0.4) * 0.8 * g;
		} else {
			c = vec3(0.94, 0.26, 0.14) * 0.2 + (w * vec3(0.94, 0.26, 0.14) + hs * 0.22) * 0.8 * g;
		}
		DIFFUSE_LIGHT += to_linear(c);
	} else if (LIGHT_IS_DIRECTIONAL) {
		if (mode == 6 && prt_use > 0.5 && dbg >= 4) {
			DIFFUSE_LIGHT += to_linear(dbg == 4 ? 4.0 * vec3(3.0 * v_t.x, 0.5 + 2.5 * v_t.y, 0.5 + 2.5 * v_t.z) : 4.0 * vec3(0.5 + 2.5 * v_t.w, 0.5 + 0.5 * v_fw.x, 0.5 + 0.5 * v_fw.z));
		} else if (mode == 6 && prt_use > 0.5) {
			if (kind == 3) { // (ps 3bb8846d: no shadow, no track light)
				DIFFUSE_LIGHT += to_linear(dbg == 1 ? 2.0 * (prt_light + prt_sun) : (dbg == 2 ? vec3(0.0) : (dbg == 3 ? 4.0 * flat_color : flat_color * prt_k * (prt_light + prt_sun))));
			} else {
				float nl = dot(NORMAL, LIGHT);
				float g = min(v_ts, max(cabin_vis(nl), ms));
				vec3 l = prt_light + prt_sun * sun_k * g;
				if (kind == 2 || kind == 4) {
					float w = clamp(nl * 0.5 + 0.5, 0.0, 1.0);
					l = mix(l, max(dir_color * w * w, vec3(gauge.x)), gauge.y) * gauge.z;
				}
				if (kind == 4) { // (ps 4d69c593)
					l *= 0.5 + 0.5 * clamp(dot(NORMAL, VIEW), 0.0, 1.0);
				}
				float rl = clamp(dot(reflect(-VIEW, NORMAL), LIGHT), 1e-4, 1.0);
				float rb = bump.w > 0.5 ? clamp(dot(reflect(-VIEW, v_nb), LIGHT), 1e-4, 1.0) : rl;
				float sp = spec.x * pow(rl, spec.y) + spec.z * pow(rb, spec.w);
				sp *= dir_scale * (kind == 1 ? 1.0 : g);
				DIFFUSE_LIGHT += to_linear(dbg == 1 ? 2.0 * l : (dbg == 2 ? vec3(4.0 * sp) : (dbg == 3 ? 4.0 * alb_g : alb_g * l + sp)));
			}
		} else if (prt_use > 0.5 && flat_prt) {
			DIFFUSE_LIGHT += to_linear(flat_color * prt_k * (prt_light + prt_sun * v_ts));
		} else if (prt_use > 0.5 && mode == 2) {
			float nl = dot(NORMAL, LIGHT);
			float h = pow(0.5 * nl + 0.5, 2.0);
			float vis = min(v_ts, max(ATTENUATION, 0.25));
			vec3 l1 = prt_light + dir_scale * dir_color * max(nl, 0.0) * vis;
			DIFFUSE_LIGHT += to_linear(2.0 * tex_k * alb_g * (0.5 * l1 + 0.5 * max(dir_color * h, vec3(0.5))));
		} else if (prt_use > 0.5 && mode == 5) {
			// (2026-12-04) the game's cabin pixel shader 09716012 (ReGPU's HLSL): the sun = c179 (SHDir) x c209
			// (CockpitDirectionalScalar) x saturate((n.l + 1) x k)^2 x min(shadow, the track lightmap's gate); k taken as
			// 0.5 (a half-Lambert squared: lights faces turned partly away, as the game's dash top / pillars)
			float w = clamp((dot(NORMAL, LIGHT) + 1.0) * 0.5, 0.0, 1.0);
			DIFFUSE_LIGHT += to_linear(alb_g * (prt_light + dir_scale * dir_color * sun_k * w * w * min(ATTENUATION, v_ts)));
		} else if (prt_use > 0.5 && mode == 4) {
			// (2026-12-01) as 3, the soft sun faded out on faces turned away from it (CrownJewel's inner A-pillar and door,
			// lit by 3 where the game's stay dark)
			float face = smoothstep(-0.1, 0.3, dot(NORMAL, LIGHT));
			DIFFUSE_LIGHT += to_linear(alb_g * (prt_light + prt_sun * sun_k * face * min(ATTENUATION, v_ts)));
		} else if (prt_use > 0.5 && mode == 3) {
			// (2026-12-01) the vertices' SH-transferred sun (soft: lights faces turned well away from it, as the game's
			// PRT does) through the shadow and the track's light under the car: RoadAtlanta's sunlit cabin is ~2-3x ours
			// with mode 1's hard n.l, CrownJewel's (the roof shades it) matches either way
			float sun_g = min(no_att ? 1.0 : ATTENUATION, max(v_ts, min_shadow));
			if (bump_nl) {
				float w_ = clamp((dot(NORMAL, LIGHT) + 1.0) * 0.5, 0.0, 1.0);
				float f_ = 0.65 * smoothstep(0.0, 1.0, w_ * w_);  // (0.65: the in-car capture's pc253.z for this shader)
				sun_g = min(v_ts, max(f_ * f_, 0.25));  // (v_ts: the gate, already smoothstepped)
			}
			DIFFUSE_LIGHT += to_linear(alb_g * (prt_light + prt_sun * sun_k * sun_g));
		} else if (prt_use > 0.5) {
			float ndl = max(dot(NORMAL, LIGHT), 0.0);
			DIFFUSE_LIGHT += to_linear(alb_g * (prt_light + dir_scale * dir_color * sun_k * ndl * min(ATTENUATION, v_ts)));
		} else if (noprt_sun > 0) {
			float nl_ = dot(NORMAL, LIGHT);
			float w_ = noprt_sun == 2 ? pow(clamp((nl_ + 1.0) * 0.5, 0.0, 1.0), 2.0) : max(nl_, 0.0);
			DIFFUSE_LIGHT += to_linear(alb_g + alb_sun * dir_scale * dir_color * sun_k * w_ * (noprt_ts >= 0.0 ? noprt_ts : max(v_ts, min_shadow)));
		} else {
			DIFFUSE_LIGHT += to_linear(alb_g);
		}
	}
}
