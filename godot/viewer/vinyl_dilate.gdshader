// The baked vinyl layer made straight (not premultiplied) and grown a few texels into the empty space around each UV
// island, so bilinear filtering and mipmaps at the island's edge do not fade the vinyl out (vinyl_bake.gd).
shader_type canvas_item;
render_mode blend_disabled, unshaded;

uniform sampler2D src : filter_nearest, repeat_disable;
uniform float texel = 0.00048828125;
uniform int radius = 4;

vec4 straight(vec4 c) {
	return c.a > 0.0001 ? vec4(c.rgb / c.a, c.a) : vec4(0.0);
}

void fragment() {
	vec4 c = texture(src, UV);
	if (c.a > 0.0001) {
		COLOR = straight(c);
	} else {
		vec4 best = vec4(0.0);
		for (int r = 1; r <= radius && best.a <= 0.0001; r++) {
			for (int k = 0; k < 8; k++) {
				float ang = float(k) * 0.785398;
				vec4 s = texture(src, UV + vec2(cos(ang), sin(ang)) * texel * float(r));
				if (s.a > best.a) {
					best = s;
				}
			}
		}
		// grown texels carry the colour, not the coverage: an island's edge keeps its own alpha
		COLOR = best.a > 0.0001 ? vec4(straight(best).rgb, 0.0) : vec4(0.0);
	}
}
