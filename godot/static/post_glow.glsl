// The sun's glow over the picture (post_bright, post_frag): the game's quad SKY_SunFlare* (its place round the camera and its
// rotation from the layout), glare x SunAdjust.scale large, its rays texture's rgb x a x glare x SunAdjust.brightness added to the
// scene in the game's gamma units (ps 6d57c2b9113d56b4; c249.z), before the bloom.
layout(set = 1, binding = 0, std430) restrict readonly buffer St { float glare; float n; float pad0, pad1; float share[8]; } st;
layout(set = 1, binding = 1, std140) uniform SunView {
	vec4 c, x, y, proj, uv0, uv1, sph, terms, misc, dep;
} V;
layout(set = 1, binding = 2) uniform sampler2D flare_tex;

vec3 sun_glow(vec2 uv) {
	float s = st.glare * V.misc.y;
	if (V.c.w < 0.5 || s <= 0.001) {
		return vec3(0.0);
	}
	vec2 ndc = (uv * 2.0 - 1.0) * vec2(1.0, -1.0);
	vec3 ray = vec3((ndc + V.proj.zw) / V.proj.xy, -1.0);
	vec3 nrm = cross(V.x.xyz, V.y.xyz);
	float t = dot(V.c.xyz, nrm) / dot(ray, nrm);
	if (!(t > 0.0)) {
		return vec3(0.0);
	}
	vec3 h = ray * t - V.c.xyz;
	vec2 l = vec2(dot(h, V.x.xyz), dot(h, V.y.xyz)) / s;
	if (any(greaterThan(abs(l), vec2(V.x.w, V.y.w)))) {
		return vec3(0.0);
	}
	vec4 f = textureLod(flare_tex, vec2(dot(V.uv0.xyz, vec3(l, 1.0)), dot(V.uv1.xyz, vec3(l, 1.0))), 0.0);
	return f.rgb * f.a * st.glare * V.misc.z;
}
