layout(location = 0) in vec3 a_pos;

void main() {
	gl_Position = V.projection * vec4((V.view * vec4(a_pos, 1.0)).xyz, 1.0);
}
