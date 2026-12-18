// Vinyls baked into a car part's own texture space (2026-12-18, vinyl_bake.gd). Each part is drawn flattened into
// its UV0 layout (POSITION = UV); each texel takes the vinyls whose box holds its car-space point and that face the
// same way as the surface (so a vinyl never reaches through to an inner panel or the other side). Output premultiplied
// (blend_premul_alpha over a transparent target); vinyl_dilate.gdshader turns it straight and closes the UV seams.
shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled, depth_draw_never, blend_premul_alpha;

uniform mat4 car_inv;                 // world -> car space
uniform int count = 0;
uniform vec4 bx[64];                  // per vinyl: car space -> its unit box (x, y, z in -0.5..0.5), rows of the affine
uniform vec4 by[64];
uniform vec4 bz[64];
uniform vec4 nrm[64];                 // its surface normal (xyz), w = the texture layer
uniform vec4 col[64];                 // its colour (linear), a = opacity
uniform sampler2DArray vin : source_color, filter_linear_mipmap, repeat_disable;

varying vec3 cpos;
varying vec3 cnrm;

void vertex() {
	vec4 w = MODEL_MATRIX * vec4(VERTEX, 1.0);
	cpos = (car_inv * w).xyz;
	cnrm = mat3(car_inv) * (mat3(MODEL_MATRIX) * NORMAL);
	POSITION = vec4(UV.x * 2.0 - 1.0, UV.y * 2.0 - 1.0, 0.5, 1.0);  // (Godot flips clip y for render targets: UV.y = 0 lands in row 0)
}

void fragment() {
	vec4 acc = vec4(0.0);
	vec3 n = normalize(cnrm);
	vec4 p = vec4(cpos, 1.0);
	for (int i = 0; i < count; i++) {
		vec3 l = vec3(dot(bx[i], p), dot(by[i], p), dot(bz[i], p));
		if (abs(l.x) > 0.5 || abs(l.y) > 0.5 || abs(l.z) > 0.5) {
			continue;
		}
		// (cull_disabled draws both faces of a part: its normal decides, front or back alike)
		if (abs(dot(n, nrm[i].xyz)) < 0.3) {
			continue;
		}
		vec4 t = texture(vin, vec3(l.x + 0.5, l.z + 0.5, nrm[i].w));
		float a = t.a * col[i].a;
		vec3 c = t.rgb * col[i].rgb;
		acc.rgb = c * a + acc.rgb * (1.0 - a);
		acc.a = a + acc.a * (1.0 - a);
	}
	ALBEDO = acc.rgb;
	ALPHA = acc.a;
}
