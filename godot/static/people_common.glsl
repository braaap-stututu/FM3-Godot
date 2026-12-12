// The 3D crowd in the static world's path (STATIC-WORLD.md): each person tested, posed and drawn by the GPU. The animation and
// the light are viewer/fm3_crowd.gdshader's. Put after common.glsl.
struct Person {
	vec4 place;     // x, y, z, yaw
	vec4 anim;      // idle: first entry, frames; cheer: first entry, frames
	uint model;
	uint tex;
	float phase;
	uint pad;
};
layout(set = 0, binding = 1, std430) readonly buffer Persons { Person persons[]; };
layout(set = 0, binding = 2, std140) uniform PeopleBlock {
	vec4 dark;      // w: the game's animation frame now (time x 30)
	vec4 light;     // w: how near a car makes a person cheer
	vec4 k;         // bones, the animation texture's width, persons, models
	vec4 lod;       // a person at least this many pixels tall: the full model; the middle one; w: 1 = the middle one always (test)
} P;
const uint LODS = 3u;
const uint CHEER = 0x80000000u;
