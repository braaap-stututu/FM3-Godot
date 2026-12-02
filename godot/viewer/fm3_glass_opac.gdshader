// FM3 window glazing (diff_spec_refl_norm_4 / diff_spec_refl_3, tools/fm3_families.py mode "refl"): the base texture lit by
// the baked lightmap (as fm3_baked.gdshader), and where its alpha (x the material's reflection amount) says so, the
// track's static environment cube (staticcarcubemap.xpr, the same map the game reflects), with a Fresnel falloff.
// All in gamma space like the game, then converted to linear for Godot's linear tone mapper.
// fm3_glass_opac: the same, alpha-blended, for diff_spec_opac_refl_3 (see-through glass: the GP main stand's window
// band, 2026-12-02; its pixel shader: alpha = P[1].z + (1 - P[1].z) x diffuse.a)
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, ambient_light_disabled, specular_disabled, diffuse_lambert;
#define FM3_GLASS_OPAC
#include "res://viewer/fm3_glass.gdshaderinc"
