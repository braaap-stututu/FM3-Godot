// FM3 window glazing (diff_spec_refl_norm_4 / diff_spec_refl_3, tools/fm3_families.py mode "refl"): the base texture lit by
// the baked lightmap (as fm3_baked.gdshader), and where its alpha (x the material's reflection amount) says so, the
// track's static environment cube (staticcarcubemap.xpr, the same map the game reflects), with a Fresnel falloff.
// All in gamma space like the game, then converted to linear for Godot's linear tone mapper.
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled, diffuse_lambert;
#include "res://viewer/fm3_glass.gdshaderinc"
