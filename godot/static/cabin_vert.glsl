#version 450
// The cabin's shadow map (FM3Cabin): the sun's view of the player's car (the game's vs a1f53c9ada87c6b4)
layout(location = 0) in vec3 pos;
layout(push_constant, std430) uniform PC { mat4 m; } P;
layout(location = 0) out float z;

void main() {
	gl_Position = P.m * vec4(pos, 1.0);
	z = gl_Position.z;
}
