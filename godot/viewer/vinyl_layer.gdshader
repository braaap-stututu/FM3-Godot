// The baked vinyl layer laid over a car part (GeometryInstance3D.material_overlay, vinyl_bake.gd): the part keeps its
// own material (paint, FM4 material, chrome...) and the vinyl draws over it in its own texture space, lit as a glossy
// film.
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled;

uniform sampler2D layer : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float roughness_v = 0.3;

void fragment() {
	vec4 t = texture(layer, UV);
	if (t.a < 0.004) {
		discard;
	}
	ALBEDO = t.rgb;
	ALPHA = t.a;
	ROUGHNESS = roughness_v;
	SPECULAR = 0.5;
	CLEARCOAT = 0.6;
	CLEARCOAT_ROUGHNESS = 0.1;
}
