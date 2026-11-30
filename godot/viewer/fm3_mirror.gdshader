// A cockpit mirror (world_view.gd _update_mirrors): the view from the driver's eye reflected in the mirror's plane,
// rendered into a viewport; each fragment looks itself up through that camera (mirror_vp: projection x view), so the
// picture sits on the glass wherever the mesh's UVs point. Dark glass while the viewport is not running.
shader_type spatial;
render_mode unshaded, cull_disabled;

uniform sampler2D view_tex : source_color, filter_linear, repeat_disable;
uniform mat4 mirror_vp;
uniform bool active = false;
uniform vec3 tint = vec3(0.55);
// The game's scheme (2026-11-30, world_view.gd _update_mirrors_game): one rear picture for all mirrors, each mirror
// showing the slice u_range of it by its mesh UV (the CR-X capture: left 0..0.3, middle 0..1, right 0.7..1, the
// mirror pixel shaders' c181/c182, c183/c184, c185/c186).
uniform bool game_uv = false;
uniform vec2 u_range = vec2(0.0, 1.0);
uniform bool flip_v = false;
uniform bool flip_u = false;
varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (!active) {
		ALBEDO = vec3(0.01, 0.012, 0.015);
	} else if (game_uv) {
		vec2 uv = vec2(mix(u_range.x, u_range.y, UV.x), flip_v ? 1.0 - UV.y : UV.y);
		if (flip_u) {
			uv.x = 1.0 - uv.x;  // (Godot's rear camera sees the picture the other way round from the game's)
		}
		ALBEDO = texture(view_tex, clamp(uv, vec2(0.0), vec2(1.0))).rgb * tint;
	} else {
		vec4 c = mirror_vp * vec4(wpos, 1.0);
		vec2 uv = c.xy / c.w * 0.5 + 0.5;
		uv.y = 1.0 - uv.y;
		ALBEDO = texture(view_tex, clamp(uv, vec2(0.0), vec2(1.0))).rgb * tint;
	}
}
