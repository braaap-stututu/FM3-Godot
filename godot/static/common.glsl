// Shared by the static world's shaders (STATIC-WORLD.md; engine/modules/fm3live/fm3_static.cpp puts #version and the
// defines in front). C++ mirrors: Chunk, Material, View.
struct Chunk {
	vec4 sphere;        // centre, radius (world)
	uint first_index;
	uint index_count;
	uint material;
	uint cls;           // the draw class (one pipeline)
	uint node;          // the scene node it came from: hidden bit (layouts, PVS)
	uint layers;        // the render layers it is in (20 bits); bits 24-30: its rank among doubles; bit 31: CHUNK_SKY
	uint base;          // the class's first command (bin 0)
	uint room;          // the commands each distance bin has room for; 0: a fixed slot at base (blended)
	vec4 cone;          // its triangles' facing: axis, half-angle; w >= 10: never back-facing as a whole
};

const uint CHUNK_SKY = 0x80000000u;    // (Chunk.layers: on the camera)
const int MODE_SKY = 100;

struct Material {       // fm3_baked / fm3_blend's uniforms, one record per scene material
	uvec4 tex;          // albedo, tex1, tex2, tex3 (numbers in the texture table)
	uvec4 tex_b;        // tex4, lightmap, flags (MF_*), mode
	vec4 scale01;
	vec4 scale23;
	vec4 rot4;
	vec4 tint0;         // w: relief_k
	vec4 tint1;         // w: nrm_scale
	vec4 tint2;         // w: paint_chan
	vec4 add0;          // w: grain_mean
	vec4 add1;          // w: alpha_cut
	vec4 color;
	vec4 bias;          // tex_bias, lm_bias, grain_bias, gain
};
const uint MF_LIGHTMAP = 1u, MF_VCLR = 2u, MF_VLIGHT = 4u, MF_CLAMPV = 8u, MF_TREEFADE = 16u, MF_SHLDR_SWAP = 32u, MF_DLIGHT = 64u, MF_VTINT = 128u, MF_COV50 = 256u, MF_COV75 = 512u;

layout(set = 0, binding = 0, std140) uniform ViewBlock {
	mat4 projection;
	mat4 view;
	vec4 cam;           // world position; w: luminance multiplier
	vec4 planes[6];     // outward, world
	uvec4 cull;         // chunk count, camera layers, class count, directional lights
	vec4 fog_color;
	vec4 fog_k;
	vec4 car_k;         // count, full radius, zero radius, on
	vec4 cars[16];      // world x, z, x, z
	vec4 ambient;
	vec4 sun;           // w: shadow_strength
	vec4 shadow_tint;   // w: the sky dome's height over the camera
	vec4 road_spec;
	vec4 road_gloss;
	vec4 sun_dir;       // w: road_spec_on
	vec4 env_zenith;    // w: road_gate_clamp
	vec4 env_horizon;   // w: road_skid_sat
	vec4 env_ground;    // w: grain_lum
	vec4 bias;          // w: alpha_mip_k
	vec4 misc;          // paint_gain, road1_gain, unlit_level, out_max
	vec4 misc2;         // relief_flip.xy, tree_cut, tree_fade_max
	vec4 shadow_px;     // directional shadow pixel size, samples, debug
	vec4 kernel[32];
	vec4 viewport;      // width, height, pixels a metre spans at 1 m
	vec4 hiz;           // hiz0's size (occlusion.glsl); z: 1 = usable; w: 1 = back-facing chunks dropped (cull.glsl)
} V;
