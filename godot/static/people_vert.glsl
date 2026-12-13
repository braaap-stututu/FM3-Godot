layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_nrm;
layout(location = 2) in vec2 a_uv;
layout(location = 3) in vec2 a_bones;   // x: bone 0 + weight 0 / 2, y: bone 1
layout(set = 0, binding = 4, std430) readonly buffer Visible { uint visible[]; };
layout(set = 0, binding = 5) uniform texture2D anim_tex;
layout(location = 0) out vec3 v_nrm;
layout(location = 1) out vec2 v_uv;
layout(location = 2) out flat uint v_tex;

vec3 entry(int e, int k) {
	int t = e * 3 + k;
	int w = int(P.k.y);
	return texelFetch(anim_tex, ivec2(t % w, t / w), 0).rgb;
}

void main() {
	uint id = visible[gl_InstanceIndex];
	Person q = persons[id & ~CHEER];
	vec3 p = a_pos;
	vec3 n = a_nrm.xyz;
	if (q.anim.y > 0.5) {
		vec2 an = (id & CHEER) != 0u && q.anim.w > 0.5 ? q.anim.zw : q.anim.xy;
		// (an.y: the frames + a hundredth of the skeleton's bones: seated 12, standing 17. 2026-12-13: one number for everybody before,
		// the first group's: the standing people's legs flew about)
		int base = int(an.x + 0.5) + int(mod(floor(P.dark.w + q.phase), floor(an.y + 0.0001))) * int(fract(an.y + 0.0001) * 100.0 + 0.5);
		int b0 = int(floor(a_bones.x + 0.0001));
		float w0 = clamp(fract(a_bones.x + 0.0001) * 2.0, 0.0, 1.0);
		vec3 r0 = entry(base + b0, 0), r1 = entry(base + b0, 1), c = cross(r0, r1);
		vec3 acc = w0 * (r0 * p.x + r1 * p.y + c * p.z + entry(base + b0, 2));
		vec3 nac = w0 * (r0 * n.x + r1 * n.y + c * n.z);
		if (w0 < 1.0) {
			int b1 = int(a_bones.y + 0.5);
			r0 = entry(base + b1, 0), r1 = entry(base + b1, 1), c = cross(r0, r1);
			acc += (1.0 - w0) * (r0 * p.x + r1 * p.y + c * p.z + entry(base + b1, 2));
			nac += (1.0 - w0) * (r0 * n.x + r1 * n.y + c * n.z);
		}
		p = acc;
		n = nac;
	}
	float s = sin(q.place.w), co = cos(q.place.w);     // (Basis(UP, yaw))
	vec3 w = q.place.xyz + vec3(co * p.x + s * p.z, p.y, co * p.z - s * p.x);
	v_nrm = vec3(co * n.x + s * n.z, n.y, co * n.z - s * n.x);
	v_uv = a_uv;
	v_tex = q.tex;
	gl_Position = V.projection * vec4((V.view * vec4(w, 1.0)).xyz, 1.0);
}
