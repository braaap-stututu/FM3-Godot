#version 450
// depth and depth squared (the game's ps 80cd4a0d0bd9d838, "cockpit_shadowMapVariance")
layout(location = 0) in float z;
layout(location = 0) out vec4 o;

void main() {
	o = vec4(z, z * z, 0.0, 1.0);
}
