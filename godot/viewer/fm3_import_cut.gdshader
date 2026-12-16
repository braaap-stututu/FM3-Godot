// fm3_import for the cut-outs (alpha scissor, alpha-to-coverage under MSAA)
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled;

#define FM3_CUT
#define FM3_A2C
#include "res://viewer/fm3_import.gdshaderinc"
