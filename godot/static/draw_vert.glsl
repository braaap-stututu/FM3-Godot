layout(constant_id = 0) const int MODE = 0;
layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_nrm;
layout(location = 2) in vec2 a_uv;
layout(location = 3) in vec2 a_uv2;
layout(location = 4) in vec4 a_uv23;
layout(location = 5) in vec4 a_col;
layout(set = 0, binding = 1, std430) readonly buffer Chunks { Chunk chunks[]; };

layout(location = 0) out vec3 v_wpos;
layout(location = 1) out vec3 v_nrm;
layout(location = 2) out vec4 v_uv;     // UV, UV2
layout(location = 3) out vec4 v_uv23;
layout(location = 4) out vec4 v_col;
layout(location = 5) out flat uint v_mat;
layout(location = 6) centroid out vec2 v_luv; // (the lightmap's UV inside the triangle: an edge pixel's centre may lie outside it, on another
                                              // patch of the atlas: bright dots along the edges in Amalfi's tunnels, 2026-12-14)
invariant gl_Position;  // (the prepass and the colour pass must agree to the bit)

void main() {
	v_wpos = MODE == MODE_SKY ? a_pos + V.cam.xyz + vec3(0.0, V.shadow_tint.w, 0.0) : a_pos;
	v_nrm = a_nrm.xyz;
	v_uv = vec4(a_uv, a_uv2);
	v_luv = a_uv2;
	v_uv23 = a_uv23;
	v_col = a_col;
	v_mat = chunks[gl_InstanceIndex].material;
	// (view, then projection, as Godot's own vertex shader: its blended decals lie on these surfaces and must get the
	// same depth)
	vec3 vertex = (V.view * vec4(v_wpos, 1.0)).xyz;
	gl_Position = V.projection * vec4(vertex, 1.0);
	// (of two surfaces in one place the later one shows: fm3_static.cpp "Doubles"; reversed depth: larger is nearer)
	gl_Position.z *= 1.0 + float((chunks[gl_InstanceIndex].layers >> 24) & 127u) * 9.5367431640625e-7;
	if (MODE == MODE_SKY) {
		gl_Position.z *= 0.001;  // (2026-12-13: the dome is 5 km round the camera and hid Amalfi's sea beyond: the game draws it behind all)
	}
#ifndef NO_LINE_BIAS
	// (2026-12-12) Road lines and decals nearer by 0.15 %: the game draws its rdline_* materials with a polygon offset (the
	// CrownJewel capture: PA_SU_SC_MODE_CNTL bits 11-12 on those draws alone). Amalfi's lie within a millimetre of the road:
	// every other triangle of an edge line was under it, a dashed line. (Reversed depth: larger is nearer.)
	if (MODE == 13 || MODE == 14 || MODE == 17) {
		gl_Position.z *= 1.0015;
	}
#endif
}
