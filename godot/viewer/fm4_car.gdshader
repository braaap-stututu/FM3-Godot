// FM4's car materials in Godot (2026-12-18; tools/fm4_materials.py writes the table, fm4_material.gd fills these).
// The colour: the material's own (FM4's DiffuseColor / BlackColor / ..., linear) or, for materials that read the
// car's texture (nodamage, interior), that texture x the colour x 2 (0.5 = neutral); a shared detail texture
// (suede's clouds, cloth) multiplies it, tiled; a shared normal map (carbon weave, leather, plastic grain, stitches)
// tiled the same; metals reflect their colour, coated materials get a clear coat.
shader_type spatial;
render_mode cull_disabled;

uniform vec3 albedo = vec3(0.5);
uniform sampler2D base_tex : source_color, filter_linear_mipmap_anisotropic;
uniform bool use_base = false;
uniform sampler2D detail_tex : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform bool use_detail = false;
uniform float detail_gain = 1.0;
uniform sampler2D normal_tex : hint_normal, repeat_enable, filter_linear_mipmap_anisotropic;
uniform bool use_normal = false;
uniform float normal_scale = 1.0;
uniform float tile = 1.0;
uniform float metallic_v = 0.0;
uniform float roughness_v = 0.5;
uniform float specular_v = 0.5;
uniform float coat = 0.0;
uniform vec3 tint = vec3(1.0);   // the booth's colour over the material (white = the material's own)
uniform bool use_tint = false;
uniform bool cutout = false;
uniform bool paint_mix = false;  // the car's nodamage: FM4 mixes the paint colour in where its alpha is 0 (as on the body)
uniform vec3 paint_col = vec3(0.5);    // the part's own material was cut out by its texture's alpha (rim spokes, grilles)

void fragment() {
	vec3 c = albedo;
	float a = 1.0;
	if (use_base) {
		vec4 b = texture(base_tex, UV);
		c = b.rgb * albedo * 2.0;
		a = b.a;
		if (paint_mix) {
			c = mix(paint_col, b.rgb, b.a);
			a = 1.0;
		}
	}
	if (cutout) {
		ALPHA = a;
		ALPHA_SCISSOR_THRESHOLD = 0.5;
	}
	if (use_detail) {
		c *= texture(detail_tex, UV * tile).rgb * detail_gain;
	}
	if (use_tint) {
		// a booth colour: the material's texture detail kept as its luminance, the hue the booth's
		float l = dot(c, vec3(0.2126, 0.7152, 0.0722)) / max(dot(albedo, vec3(0.2126, 0.7152, 0.0722)), 0.02);
		c = tint * clamp(l, 0.0, 2.0);
	}
	ALBEDO = clamp(c, 0.0, 1.0);
	METALLIC = metallic_v;
	ROUGHNESS = roughness_v;
	SPECULAR = specular_v;
	if (use_normal) {
		NORMAL_MAP = texture(normal_tex, UV * tile).rgb;
		NORMAL_MAP_DEPTH = normal_scale;
	}
	CLEARCOAT = coat;
	CLEARCOAT_ROUGHNESS = 0.05;
}
