// The rear-view mirror FM3 shows at the top of the screen outside the cockpit (hood, bumper, chase views; world_view.gd
// _update_hud_mirror, 2026-12-16): a rounded panel with the rear camera's picture, left and right as in a mirror. Drawn in the
// 3D view in front of the camera, so it passes through the game's post pass as the cockpit's mirrors do (same tint).
shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled, depth_draw_never, blend_mix, shadows_disabled;

uniform sampler2D view_tex : source_color, filter_linear, repeat_disable;
uniform float tint = 1.1;
uniform vec2 px = vec2(820.0, 218.0);  // the panel's size in screen pixels
uniform float radius = 10.0;

void fragment() {
	vec2 p = UV * px;
	vec2 q = abs(p - px * 0.5) - (px * 0.5 - vec2(radius));
	float d = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
	if (d > 0.5) {
		discard;
	}
	vec3 c = texture(view_tex, vec2(1.0 - UV.x, UV.y)).rgb * tint;
	ALBEDO = mix(c, vec3(0.02), 0.8 * smoothstep(-2.5, -1.0, d));  // (a thin dark rim)
	ALPHA = clamp(0.5 - d, 0.0, 1.0);
}
