// FM3's static world, lit as the game lights it: albedo x lerp(ambient c247, sun c248, colour lightmap), computed on
// the raw (gamma-space) texture values as the Xbox 360 does, then converted to linear for Godot (with the linear tone
// mapper the screen gets exactly that value). Godot's own lighting adds nothing (no N.L, no ambient): the sun only
// takes light away where a dynamic object (car, person) shadows the surface, as FM3's shadow map does over its baked world.
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled, diffuse_lambert;
#include "res://viewer/fm3_baked.gdshaderinc"
