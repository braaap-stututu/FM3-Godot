// fm3_baked for merged meshes, one texture class each, cut-outs with alpha-to-coverage (fm3_baked_array1.gdshaderinc)
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled, diffuse_lambert;
#define FM3_A2C
#include "res://viewer/fm3_baked_array1.gdshaderinc"
