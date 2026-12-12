// The five levels, a fifth each (ps df15fc5d1a4aef25)
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D l0;
layout(set = 0, binding = 1) uniform sampler2D l1;
layout(set = 0, binding = 2) uniform sampler2D l2;
layout(set = 0, binding = 3) uniform sampler2D l3;
layout(set = 0, binding = 4) uniform sampler2D l4;
layout(set = 0, binding = 5, rgba16f) uniform restrict writeonly image2D dst;

void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(p, ivec2(P.size)))) {
		return;
	}
	vec2 uv = (vec2(p) + 0.5) / P.size;
	vec3 c = textureLod(l0, uv, 0.0).rgb + textureLod(l1, uv, 0.0).rgb + textureLod(l2, uv, 0.0).rgb + textureLod(l3, uv, 0.0).rgb + textureLod(l4, uv, 0.0).rgb;
	imageStore(dst, p, vec4(c * 0.2, 1.0));
}
