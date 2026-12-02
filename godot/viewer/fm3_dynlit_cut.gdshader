// FM3's sun-lit track surfaces without a lightmap (barriers, walls, props: barr_shad_diff_spec_nolm_1 and kin), the game's
// formula from the captured pixel shader 0e7558eb6ace5e51 (2026-11-24): in gamma space
//   colour = albedo x (ambient + (sun - ambient) x n.l x lerp(LightAmbient, 1, sun visibility))
// with ambient c247 (0.14, 0.14, 0.18), sun = TrackSettings LightColor c248 (1.58, 1.57, 1.5) and LightAmbient c240
// (0.32, 0.37, 0.45) where the shadow map says shade. Godot's standard lighting (sun 1.3 linear, flat ambient) left the
// CrownJewel pit wall's sunlit face at 202 where the game has 248.
// fm3_dynlit_cut: the same for alpha-scissor materials (chain-link fences without a lightmap), 2026-12-02
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled;

#define FM3_CUT
#define FM3_A2C
#include "res://viewer/fm3_dynlit.gdshaderinc"
