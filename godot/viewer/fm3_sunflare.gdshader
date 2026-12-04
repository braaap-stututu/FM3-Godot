// FM3's sun glow (2026-12-03): the track's SKY_SunFlare_* quad (shader flare_diff_opac_rgba, about 1847 units across
// round its own origin, the sun's rays texture), which the game draws after the sky with additive blending (ONE, ONE),
// no depth test, through a matrix its CPU builds each frame. Measured in a MapleValley capture (cap-maplesun, the grid,
// REGPU_TRACE_VC): the sun sphere (SKY_Sun_001, sun_contribution, radius 33) and the glow share one translation, the sun
// 2420 units deep at the top edge of the view = 2807 units from the camera (the sphere's matrix unscaled); the glow's
// rotation / scale part was all zero in that frame: the occlusion query (the sphere, drawn with the sky's colours
// inside it) had passed no samples. Its pixel shader, disassembled: colour = texture.rgb x texture.a x c2.z x c0.x
// (c0 = the material's P[0], 1).
// Here: the quad turned to face the camera along the sun's direction at the measured angular scale (`size` = 1 / 2807
// per quad unit), its brightness x the unoccluded share of the sun sphere's disc (25 depth samples over it: on screen
// and nothing nearer than the sun; the game's query counts the same pixels and shrinks the quad instead).
shader_type spatial;
render_mode unshaded, blend_add, depth_test_disabled, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

uniform sampler2D albedo_tex : filter_linear_mipmap, repeat_disable, hint_default_black;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);  // world, towards the sun
uniform float size = 0.000356;  // tan(angle) per quad unit (1 / 2807)
uniform float disc = 0.01176;  // the sun sphere's angular radius (33 / 2807)
// (scene units: anything nearer covers the sun. Not the sun's 2807: the sky dome, 1749 high, is nearer than that
// overhead and would hide the sun from itself; the game's sphere is drawn after the dome against the scene's depth,
// which its dome does not block. 1500 = the scene, not the sky)
uniform float sun_dist = 1500.0;
uniform float gain = 1.0;
uniform float occlusion = 1.0;  // (0: always fully visible, a test)
uniform float vis_min = 0.05;
uniform bool vis_frac = false;  // (the game's c1.x: below this visible fraction no glow)

varying flat vec3 v_d;
varying flat vec3 v_r;
varying flat vec3 v_u;

vec3 to_linear(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void vertex() {
	vec3 d = normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz);  // view space (the camera looks down -z)
	vec3 up = abs(d.y) < 0.999 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
	vec3 r = normalize(cross(up, d));
	vec3 u = cross(d, r);
	v_d = d;
	v_r = r;
	v_u = u;
	float s = size * step(0.0, -d.z);  // (nothing when the sun is behind the camera)
	vec3 p = d + (r * VERTEX.x + u * VERTEX.y) * s;
	POSITION = PROJECTION_MATRIX * vec4(p, 1.0);
}

void fragment() {
	float seen = 0.0;
	for (int i = -2; i <= 2; i++) {
		for (int j = -2; j <= 2; j++) {
			vec3 p = v_d + (v_r * float(i) + v_u * float(j)) * (disc * 0.5);
			vec4 c = PROJECTION_MATRIX * vec4(p, 1.0);
			vec2 ndc = c.xy / c.w;
			if (c.w <= 0.0 || abs(ndc.x) > 1.0 || abs(ndc.y) > 1.0) {
				continue;  // (off screen: the game's sphere is clipped there too)
			}
			float z = textureLod(depth_tex, ndc * 0.5 + 0.5, 0.0).r;
			vec4 vp = INV_PROJECTION_MATRIX * vec4(ndc, z, 1.0);
			seen += step(sun_dist, -vp.z / vp.w);
		}
	}
	float vis = mix(1.0, seen / 25.0, occlusion);
	// (2026-12-04, a sun-facing capture on Autopark: the glow's c1 = (0.05, the query's visible fraction 0.0209 = 48 of
	// 2468 samples) and its matrix zero: the game draws no glow below 5% of the sun visible)
	vis = vis < vis_min ? 0.0 : vis;
	// (2026-12-04 night, a sun-facing Autopark capture with the camera saved: the game drew its glow at full strength with
	// 7.4% of the sun visible: a gate, not a factor. FM3_SUNFLARE_FRAC=1: x the visible share as before)
	if (!vis_frac) {
		vis = vis > 0.0 ? 1.0 : 0.0;
	}
	vec4 t = texture(albedo_tex, UV);  // (the game's gamma-space numbers, as the sky's)
	ALBEDO = to_linear(t.rgb * t.a * gain) * vis;
}
