layout(location = 0) in vec3 v_nrm;
layout(location = 1) in vec2 v_uv;
layout(location = 2) in flat uint v_tex;
layout(location = 0) out vec4 o_color;
layout(set = 0, binding = 6) uniform sampler samp;
layout(set = 1, binding = 0) uniform texture2D people_tex[PEOPLE_TEX];

void main() {
	vec3 t = texture(sampler2D(people_tex[nonuniformEXT(v_tex)], samp), v_uv).rgb;
	float ndl = clamp(dot(normalize(v_nrm), normalize(V.sun_dir.xyz)), 0.0, 1.0);
	vec3 c = max(t * (P.dark.rgb + (P.light.rgb - P.dark.rgb) * ndl), vec3(0.0));
	o_color = vec4(mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c)) * V.cam.w, 1.0);
}
