// The track's moving signs (anim_diff_scrollu / v / uv, anim_diff_filmstripuv, with and without _glow; disassembled 2026-12-13):
// in gamma space  colour = t x (1 + t.a x glow) x lerp(DarkColor, LightColor, lightmap), the texture scrolled (a turn every
// 1 / scroll seconds) or stepped through its frames. TimeGain.x is the scene's time in seconds.
shader_type spatial;
render_mode cull_disabled, unshaded, ambient_light_disabled, specular_disabled;
#include "res://viewer/fm3_fog.gdshaderinc"

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D light_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec3 ambient = vec3(0.14, 0.14, 0.18);
uniform vec3 sun = vec3(1.58, 1.57, 1.5);
uniform float out_max = 1.0;
uniform float tex_bias = 0.0;
uniform float lm_bias = 0.0;
uniform vec2 scroll = vec2(0.0);  // (turns a second)
uniform vec2 frames = vec2(0.0);  // (columns, rows; 0 = no film strip)
uniform vec2 cycle = vec2(1.0);  // (seconds through all columns, all rows)
uniform float start = 0.0;
uniform float glow = 0.0;

void fragment() {
	vec2 uv = UV + fract(scroll * TIME);
	vec2 dx = dFdx(UV);
	vec2 dy = dFdy(UV);
	if (frames.x > 0.0) {
		vec2 f = floor(fract((TIME + start) / cycle) * frames);
		uv = (UV + f) / frames;
		dx /= frames;
		dy /= frames;
	}
	float k = exp2(tex_bias);
	vec4 t = textureGrad(albedo_tex, uv, dx * k, dy * k);  // (the steps between frames would blur the edges' mips)
	vec3 lm = texture(light_tex, UV2, lm_bias).rgb;
	vec3 c = clamp(fm3_fog(t.rgb * (1.0 + t.a * glow) * mix(ambient, sun, lm), VERTEX), 0.0, out_max);
	ALBEDO = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}
