"""fm3_families.py: FM3 track shader families -> render recipes for the viewer (godot/viewer/fm3_blend.gdshader).

Worked out from the captured frame (tools/fm3_shaders.py: per hardware slot, the material slot it reads and its UV
transform) and the pixel shaders' disassembly (tools/fir_disasm.py --pixel). The pixel shader's constants c0..cN are
the material's parameter vectors (fm3_track._parse_materials); hardware slot k reads material slot k; slot 7 is the
lightmap. All UV pairs are u16 pairs decoded with the mesh's UV tile and offset (fm3_track.uv_pair).

  terrain blend (terr_blnd_spec_3, terr_2_blnd_spec_3, shldr_blnd_spec_3, road_blnd_diff_spec_3, ..._vclr_...):
      albedo = lerp(t0 * tint0, t1 * lerp(1, tint1, vertex alpha), t2.r)
      t0 at UV_a * P[k].xy, t1 at UV_b * P[k+1].xy, t2 (mask) and the lightmap at UV_c; P[k] is the material's
      specular vector (z = intensity, w = power), tint0 = P[0] when k > 0, tint1 = P[k+2] (vertex-colour variants).
      UV_a, UV_b, UV_c: the u16 pairs from byte 16 (stride 24: a = b = 16, c = 20; stride 28: 16, 20, 24; stride 32
      with vertex colour (ARGB at byte 20): 16, 24, 28).
  curb (shldr_road_blnd_spec_3): t0 at UV0 * lerp(P[0].rgb, 1, t1.g at UV1) (disassembly of ps aa004de7).
  refl (diff_spec_refl_norm_4, diff_spec_refl_3: windows): t0 at UV0 * P[0].yz lit by the lightmap, plus the
      environment reflection * t0.a * P[0].x (disassembly of ps f4e339d2; the viewer stands in a sky gradient for the
      game's cube map).
  road (road_blnd_2, road_4clr_blnd_2): t0 = a grain texture in world space (x, z) * P[1].x,
      t1 = the surface (marks, patches) at UV0; albedo = t1 * 0.34 * grain / mean(grain) (0.34 calibrated against the
      game's screenshot, as profiles/fm3/materials.json's asphalt).
  paint (shldr_4clr_blnd_mask_2): grain as road; the paint mask is t1's alpha at UV0; albedo = lerp(0.16 * grain,
      P[2].rgb * 0.75 + sheen, mask) (the capture rule for this shader, profiles/fm3/materials.json).
  Not seen in the capture, inferred from their textures (slot 0 asphalt grain, slot 1 tyre-mark multiplier, slot 2
  dirt, slot 3 channel mask: red high on the asphalt, low at the edges) and the captured rdedg_..._ovly_blur_4 shader:
  road (road_blnd_diff_spec_3): as road, grain at world (x, z) * P[0].x.
  edge (rdedg_blnd_diff_spec_bump_4, stride 36): lerp(dirt, road, mask.r); UV0 (marks, dirt * P[3].xy) at byte 16,
      the 0..1 edge mask at 20, the lightmap at 24.
  mix (shldr/terr_blnd_spec_vclr_mix_3): lerp(slot 0 at UV0 * P[0].xy, slot 3 at UV0 * P[3].xy, slot 2 mask.r);
      UV0 at byte 20 (16 is a vertex colour), mask and lightmap at 24.
  (Those UV0 offsets: the one u16 pair with the same density in every mesh, 0.143 UV per metre.)
"""
import re

BLEND = re.compile(r'^(terr_(2_)?blnd_spec_(3|vclr_3)|shldr_blnd_spec_3)')
ROAD = re.compile(r'^(road_blnd_2|road_4clr_blnd)')
CURB = re.compile(r'^shldr_road_blnd')
ROAD_DIFF = re.compile(r'^road_blnd_diff_spec')
EDGE = re.compile(r'^rdedg_blnd_diff_spec_bump')
MIX = re.compile(r'^(shldr|terr)_blnd_spec_vclr_mix')
PAINT = re.compile(r'^shldr_4clr_blnd_mask')
def reflective(shader, params, stride, slots, rec):
    """The 'refl2' recipe (2026-12-13) of a material whose shader reads its own reflection cube (slot 1): draw_frag.glsl mode 29, or
    None. rec: what recipe() gives it without the cube. All disassembled; S = the specular map (slot 0, its alpha), D = the diffuse
    (slot 2), C = the cube; rot = [gain, glow, alpha floor, kind]:
      0  (D (1 + glow D.a) + P[0].x S.a C) x gain x light     diff_spec(_opac)_refl_3 / norm_4, diff_refl_3, .._glow_3 / _glow_4
      1  D (P[0].x S.a C + lerp(D, palette, mask)) x gain x light                              diff_clr_spec_opac_refl_4
      2  D x light + S.a C                                                                     diff_opac_refl_3 (New York)
    alpha = mix(floor, 1, D.a); 3 = kind 0 with the alpha of a fifth texture (SPECRA, glow_4)"""
    if len(slots) < 3 or slots[0] < 0 or slots[1] < 0 or slots[2] < 0 or not params or stride < 20:
        return None
    base = {'mode': 'refl2', 'src0': 16, 'src1': 16, 'mask': None, 'lm': None, 'vclr': False, 'tint1': [1.0, 1.0, 1.0]}
    p0 = [float(v) for v in params[0]]
    p1 = [float(v) for v in params[1]] if len(params) > 1 else [1.0, 1.0, 1.0, 1.0]
    if shader.startswith('diff_clr_spec_opac_refl') and len(slots) >= 5 and min(slots[:5]) >= 0:
        return dict(base, lm=20 if stride >= 24 else None, scale0=p0[1:3], scale1=p1[:2], tint0=[p0[0]] * 3, rot=[p0[3], 0.0, p1[2], 1.0],
                    opacity=p1[2], slots=[slots[0], slots[2], slots[3]], palette_slot=slots[4])
    if shader == 'diff_opac_refl_3':
        return dict(base, scale0=p0[:2], scale1=p1[:2] if len(params) > 1 else p0[:2], tint0=[1.0] * 3, rot=[1.0, 0.0, 0.0, 2.0], opacity=0.0,
                    slots=[slots[0], slots[2]])
    if shader == 'diff_spec_opac_refl_glow_4' and len(slots) >= 4 and slots[3] >= 0:
        return dict(base, scale0=p0[1:3], scale1=p1[:2], tint0=[p0[0]] * 3, rot=[1.0, p0[3], p1[2], 3.0], opacity=p1[2],
                    scale2=[float(v) for v in params[2][:2]] if len(params) > 2 else [1.0, 1.0],
                    slots=[slots[0], slots[2], slots[3]])
    if rec is None or rec.get('mode') != 'refl' or not rec.get('has_diffuse'):
        return None
    op = rec.get('opacity')
    return dict(base, src0=rec['src0'], src1=rec['src1'], scale0=rec['scale0'], scale1=rec['scale1'], tint0=[float(rec['tint0'][0])] * 3,
                rot=[float(rec['gain']), float(rec.get('glow', 0.0)), 1.0 if op is None else float(op), 0.0], opacity=op, slots=rec['slots'])


REFL = re.compile(r'^diff_spec_(opac_)?refl_(norm_4|3)$')
OVLY = re.compile(r'^road_diff_spec_ovly_2$')
# (2026-12-04: shldr_blnd_spec_norm_5, Amalfi / AmalfiGP's shoulders, 59 meshes: the same pixel shader without P[2]
# (SHLDR_BLND_SPEC_NORM_5.fxobj disassembled: lerp(lerp(A, B, v.g), C, v.b) * v.r * c0 * light; A at in4 * c1.x, B at
# in5 * c1.y, C at in4 * c1.z, v at in5, the lightmap at in6): z = 1)
BLEND3 = re.compile(r'^(terr|shldr)_blnd_spec_norm_5$')
ROAD3 = re.compile(r'^road_3clr_blnd_2$')
SHEEN = (0.1, 0.13, 0.17)


def recipe(shader, params, stride, slots):
    """A render recipe dict for a mesh's material, or None (then the plain base texture is used)."""
    if not shader or not slots:
        return None
    vclr = 'vclr' in shader
    if BLEND.match(shader):
        pairs = [o for o in range(16, stride - 3, 4) if not (vclr and o == 20)]
        if len(pairs) < 2 or len(slots) < 3 or min(slots[:3]) < 0:
            return None
        # (the specular vector's intensity: 0.2..1.2 on CrownJewel, 1.5 on Catalunya's verges, 2.0 on AmalfiGP; above
        # 1.0 the recipe used to be skipped and the verge drew its slot 0 alone: gravel where the game has lawn)
        k = next((i for i, p in enumerate(params) if 0.05 <= p[2] <= 4.0 and p[3] >= 5), None)
        if k is None:
            # (2026-12-01) a specular vector with intensity 0 (AmalfiGP's terr_blnd_spec_3: P[1] = (4, 4, 0, 10), its
            # cement, rock, lemon grove and grass: slot 0 alone before); only when nothing else matched
            k = next((i for i, p in enumerate(params) if 0.0 <= p[2] <= 4.0 and p[3] >= 5), None)
        shldr3 = shader == 'shldr_blnd_spec_3' and len(params) > 2 and abs(params[1][3] - 1.0) < 1e-3
        if k is None and shldr3:
            # (2026-12-01) the NurburgringF1's and Amalfi's shldr_blnd_spec_3: P[0] = (1, 1, 0.7, 1.5), P[2].z 10: the
            # same layout as below (the test above wants P[0].w >= 5): drawn by slot 0 alone before (dirt for grass)
            k = 0
        if k is None and shader.startswith('terr_2_blnd_spec_vclr'):
            k = 0  # (2026-12-12, disassembled: always P[0] = A's scale, specular; P[1] = B's scale; P[2] = B's tint by the colour's alpha)
        if k is None:
            return None
        tint0 = list(params[0][:3]) if k > 0 else [1.0, 1.0, 1.0]
        s1 = k + 1
        tint1 = list(params[k + 2][:3]) if (vclr and k + 2 < len(params)) else [1.0, 1.0, 1.0]
        if k == 0 and len(params) > 2 and abs(params[1][3] - 1.0) < 1e-3 and (params[2][2] == 0.0 or shldr3):
            # shldr_blnd_spec_3 (disassembled, SHLDR_BLND_SPEC_3.fxobj): lerp(A, B * P[1].rgb, v), A at UV * P[0].xy,
            # B at the same UV * P[2].xy (P[1]: (1,1,1) on CrownJewel, greys and browns on Catalunya)
            tint1, s1 = list(params[1][:3]), 2
        return {'mode': 'blend', 'src0': pairs[0], 'src1': pairs[1] if len(pairs) >= 3 else pairs[0],
                'mask': pairs[-1], 'lm': pairs[-1], 'vclr': vclr and stride == 32,
                'scale0': list(params[k][:2]), 'scale1': list(params[s1][:2]) if s1 < len(params) else [1.0, 1.0],
                'tint0': tint0, 'tint1': tint1, 'slots': slots[:3]}
    pairs = list(range(16, stride - 3, 4))
    if shader in ('diff_refl_3', 'diff_spec_refl_glow_3') and len(slots) >= 3 and slots[0] >= 0 and slots[2] >= 0 and len(params) >= 2 and pairs:
        # (2026-12-13, disassembled) diff_refl_3: (2 t2 + P[0].x spec.a cube) P[0].w; diff_spec_refl_glow_3 (New York): t2 (1 + P[0].w t2.a)
        # + P[0].x spec.a cube; no recipe before: the mask or the bare texture
        glow_ = 'glow' in shader
        return {'mode': 'refl', 'src0': pairs[0], 'src1': pairs[0], 'mask': None, 'lm': None, 'vclr': False,
                'scale0': list(params[0][1:3]), 'scale1': list(params[1][:2]), 'tint0': [params[0][0] * (1.0 if glow_ else 0.5)] * 3,
                'tint1': [1.0, 1.0, 1.0], 'slots': [slots[0], slots[2]], 'has_diffuse': True,
                'gain': 1.0 if glow_ else 2.0 * float(params[0][3]), 'glow': float(params[0][3]) if glow_ else 0.0}
    if REFL.match(shader) and slots and slots[0] >= 0 and params and pairs:
        # windows and glazing (diff_spec_refl_norm_4 / diff_spec_refl_3; captured ps f4e339d2): the SPEC mask t0 (slot 0)
        # at UV0 * P[0].yz, its alpha x P[0].x the environment cube's reflection; the colour is the Diffuse texture,
        # material slot 2 at UV0 * P[1].xy (the shaders' constant tables, every track; until 2026-11-25 the SPEC mask was
        # drawn as the colour: MapleValley's glass office front a dark wall)
        # (has_diffuse: slot 2 filled. Until 2026-12-01 it compared the two slots' textures, so a sign whose SPEC mask and
        # diffuse are the same texture (the GP's Mercedes-Benz banner, 'stripe', diff_spec_refl_3 [b78, b49, b78]) drew
        # no diffuse: a dark reflection where the game shows the white-on-blue banner)
        has_d = len(slots) > 2 and slots[2] >= 0
        diff = slots[2] if has_d else slots[0]
        return {'mode': 'refl', 'src0': pairs[0], 'src1': pairs[0], 'mask': None, 'lm': None, 'vclr': False,
                'scale0': list(params[0][1:3]), 'scale1': list(params[1][:2]) if len(params) > 1 else [1.0, 1.0],
                'tint0': [params[0][0]] * 3,
                # reflection tint (teal glass; in diff_spec_opac_refl_3 P[2] is the specular power, (40, 0, 0): not a tint)
                'tint1': list(params[2][:3]) if len(params) > 2 and '_opac_' not in shader else [1.0, 1.0, 1.0],
                'slots': [slots[0], diff], 'has_diffuse': has_d,
                # the final gain: P[0].w in diff_spec_refl_3 (its ps: (diffuse + spec.a x P[0].x x cube) x c0.w x light),
                # P[2].z in diff_spec_refl_norm_4 (2026-12-01; the viewer used P[2].z for both); none in
                # diff_spec_opac_refl_norm_4 (its ps, 2026-12-02: c0.w is the alpha floor there; with P[2].z, 0, Sebring's
                # pit building's glass front drew black where the game's is light reflective glass)
                'gain': (float(params[0][3]) if shader.endswith('_3') else
                         1.0 if '_opac_' in shader else (float(params[2][2]) if len(params) > 2 else 1.0)),
                # diff_spec_opac_refl_3 (2026-12-02, the GP stand's window band): the same colour, alpha = mix(P[1].z, 1,
                # diffuse.a), blended (its ps disassembled); diff_spec_opac_refl_norm_4: alpha = mix(P[0].w, P[1].z,
                # diffuse.a) (ps: e0.w = (c1.z - c0.w) x diffuse.a + c0.w; P[1].z is 1 on Sebring's, so mix(P[0].w, 1, a))
                'opacity': ((float(params[1][2]) if shader.endswith('_3') else float(params[0][3]))
                            if '_opac_' in shader and len(params) > 1 else None)}
    if shader in ('shldr_blnd_3', 'terr_blnd_3', 'terr_blnduv2_spec_3') and len(slots) >= 3 and min(slots[:3]) >= 0             and len(params) >= 3 and stride >= 28:
        # Disassembled (tools/fm3_trackshader.py): albedo = lerp(A, B, value) with per-shader parameters; UV pairs: A 16,
        # B 20 (terr_blnduv2: 16), value 24 (terr_blnduv2: 20), lightmap 24
        #   shldr_blnd_3: A * P[0].xy, B * P[2].xy tinted P[1].rgb, all x P[0].z (RoadAmerica, Sebring, Tsukuba, RoadAtlanta)
        #   terr_blnd_3 / terr_blnduv2_spec_3: A * P[1].xy tinted P[0].rgb, B * P[2].xy (LagunaSeca, AmalfiGP, Motegi)
        if shader == 'shldr_blnd_3':
            g = params[0][2]
            sc0, sc1, t0, t1 = params[0][:2], params[2][:2], [g] * 3, [params[1][i] * g for i in range(3)]
        else:
            sc0, sc1, t0, t1 = params[1][:2], params[2][:2], list(params[0][:3]), [1.0, 1.0, 1.0]
        uv2 = shader == 'terr_blnduv2_spec_3'
        return {'mode': 'blend', 'src0': 16, 'src1': 16 if uv2 else 20, 'mask': 20 if uv2 else 24, 'lm': 24, 'vclr': False,
                'scale0': list(sc0), 'scale1': list(sc1), 'tint0': t0, 'tint1': t1, 'slots': slots[:3]}
    if shader in ('road_2blnd_uv3_3', 'road_2blnd_3') and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 4:
        # Disassembled: grain g (slot 0) at world (x, z) * P[1].x, colour c (slot 1) at UV 16 * P[1].yz, value v = slot
        # 2's green at the lightmap's UV * P[3].xy (uv3_3: 16, else 20)
        #   road_2blnd_uv3_3 (RoadAmerica): lerp(g.a * P[0], (g + P[2]) * c, v)
        #   road_2blnd_3 (RoadAtlanta, Sebring, Sunset): g * P[0] + v * c * (g + P[2] - g * P[0])
        uv3 = shader == 'road_2blnd_uv3_3'
        return {'mode': 'road2u' if uv3 else 'road2', 'src0': 'xz', 'src1': 16, 'mask': 16 if uv3 else 20,
                'lm': 16 if uv3 else 20, 'vclr': False, 'scale0': [params[1][0]] * 2, 'scale1': list(params[1][1:3]),
                'scale2': list(params[3][:2]), 'tint0': list(params[0][:3]), 'tint1': list(params[2][:3]), 'slots': slots[:3]}
    if shader == 'rdedg_diff_opac_2' and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 2 and stride >= 28:
        # road-edge decals (disassembled): t0 at UV 16 * P[0].xy, opacity = t1.a at UV 24 * P[1].xy, the lightmap at 20;
        # drawn as an opaque t0 they were solid strips along the track edges (fm3_blend_alpha.gdshader)
        return {'mode': 'opac2', 'src0': 16, 'src1': 24, 'mask': None, 'lm': 20, 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': list(params[1][:2]), 'tint0': [1.0, 1.0, 1.0],
                'tint1': [1.0, 1.0, 1.0], 'add0': [float(params[0][2]), float(params[0][3]), 0.0], 'slots': slots[:2]}  # (add0: the sun's shine, strength x t0 and power)
    if shader in ('rdline_diff_opac_2', 'rddet_diff_opac_2', 'rdline_mip_diff_opac_2') and slots and slots[0] >= 0 and params \
            and stride >= 24:
        # road decals (Fujimi's zebra crossings: material 'sidewalk'; RDLINE_DIFF_OPAC_2.fxobj disassembled, 2026-12-01):
        # t0.rgb x P[0].z x the lightmap, opacity t0.a; t0 at UV 16 x P[0].xy, the lightmap at 20. No recipe before: drawn
        # opaque by its base texture, a grey band over the crossing. Drawn by the opac2 mode with t0 as its own opacity
        # (rddet_diff_opac_2, road cracks and patches on the Nordschleife, MapleValley, Mugello, Sebring, and
        # rdline_mip_diff_opac_2, the Nurburgring's lines: the same code; their soft alpha (cracks at most 180 of 255) was
        # cut out at 0.5 by the plain path)
        return {'mode': 'opac2', 'src0': 16, 'src1': 16, 'mask': None, 'lm': 20, 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': list(params[0][:2]), 'tint0': [float(params[0][2])] * 3,
                'tint1': [1.0, 1.0, 1.0], 'add0': [float(params[0][3]), float(params[1][0]) if len(params) > 1 else 10.0, 0.0], 'slots': [slots[0], slots[0]]}
        # (2026-12-14: x P[0].z, and the sun's shine t0 x P[0].w to the power P[1].x: the tar of Mugello's cracks is 2 and 6 and melts into
        # the sunlit road; the lines 0.8. Both were left out until then)
    if shader == 'rdline_blnd_diff_spec_opac_3' and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 3 and stride >= 24:
        # NewYork's road lines (disassembled): as rdline_blnd_spec_opac_3, but the opacity is a third texture's alpha
        # (Opacity_Map, slot 2 = material slot 3 here, at UV 16 * P[2].xy); drawn opaque they were bright white bars
        return {'mode': 'rdline3', 'src0': 16, 'src1': 20, 'mask': None, 'lm': 20, 'vclr': False,
                'scale0': list(params[1][:2]), 'scale1': [1.0, 1.0], 'scale2': list(params[2][:2]),
                'tint0': list(params[0][:3]), 'tint1': [params[1][2]] * 3, 'slots': slots[:3]}
    if shader in ('rdline_blnd_diff_opac_2', 'rdline_blnd_spec_opac_3', 'rdline_blnd_spec_opac_alph_3') and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 3 and stride >= 24:
        # road lines (both disassembled, the same code): lerp(P[0].rgb, t0, t1) * P[1].z, t0 at UV 16 * P[1].xy (opacity
        # t0.a), t1 (material slot 1, the road alpha) at UV 20 * P[2].xy, the lightmap at 20. (rdline_blnd_spec_opac_3 was
        # fitted by eye before: alpha = the line's red, colour x 0.6 = what P[1].z is on Catalunya; CrownJewel's 0.8)
        # (rdline_blnd_spec_opac_alph_3, LagunaSeca / MapleValley / Mugello, disassembled 2026-12-03: the same code; no
        # recipe before: the line texture alone, opaque)
        return {'mode': 'rdline2', 'src0': 16, 'src1': 20, 'mask': None, 'lm': 20, 'vclr': False,
                'scale0': list(params[1][:2]), 'scale1': list(params[2][:2]), 'tint0': list(params[0][:3]),
                'tint1': [params[1][2]] * 3, 'slots': slots[:2]}
    if shader == 'rdedg_blnd_diff_spec_ovly_blur_4' and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 3 and stride == 28:
        # (2026-12-13, disassembled: CrownJewel's road edges) light x lerp(S, lerp(g P[1], g + P[2], o.a) o.rgb, e): S the shoulder (slot
        # 0) at UV 16 x P[0].xy, g the grain (slot 1) at the ground's x / z x P[0].z, o the road's overlay (slot 2) and the lightmap at
        # UV 20, e the edge's mask (slot 3) at UV 24. No recipe before: the shoulder alone
        return {'mode': 'edgeroad', 'src0': 16, 'src1': 20, 'mask': 24, 'lm': 20, 'vclr': False, 'scale0': list(params[0][:2]),
                'scale1': [1.0, 1.0], 'tint0': list(params[1][:3]), 'tint1': list(params[2][:3]), 'rot': [float(params[0][2]), 0.0, 0.0, 0.0],
                'slots': [slots[0], slots[2], slots[3], slots[1]]}
    if shader.startswith('diff_clr_spec_opac_refl') and len(slots) >= 5 and min(slots[:5]) >= 0 and len(params) >= 2:
        # palette-painted props with a reflection (Fujimi's parked cars; DIFF_CLR_SPEC_OPAC_REFL_4.fxobj disassembled,
        # 2026-12-01): diffuse (slot 2) at UV * P[1].xy x P[0].w x lerp(diffuse, palette colour, the paint mask (slot 3)),
        # the palette (slot 4) at u = ModelData.x / 32 (the instance's data_x), + the cube by the spec map (slot 0, left
        # out). Drawn by its base texture before: every parked car white
        return {'mode': 'palette', 'src0': 16, 'src1': 16, 'mask': None, 'lm': 20 if stride >= 24 else None, 'vclr': False,
                'scale0': list(params[1][:2]), 'scale1': [1.0, 1.0], 'tint0': [params[0][3]] * 3, 'tint1': [1.0, 1.0, 1.0],
                'slots': [slots[2], slots[3]], 'palette_slot': slots[4]}
    if shader == 'terr_blnd_spec_4' and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 3 and stride == 28:
        # (2026-12-13, disassembled: Suzuka's hillsides, stands and gravel) lerp(A x B.a, C, V) per channel: A (slot 0) at UV 16 x P[0].xy, B (slot
        # 1, its alpha) at UV 20 x P[1].xy, C (slot 2) at UV 16 x P[2].xy, V (slot 3) at UV 20; the lightmap at 24. No recipe before: A alone
        return {'mode': 'terr4', 'src0': 16, 'src1': 20, 'mask': 20, 'lm': 24, 'vclr': False, 'scale0': list(params[0][:2]),
                'scale1': list(params[1][:2]), 'scale2': list(params[2][:2]), 'tint0': [1.0, 1.0, 1.0], 'tint1': [1.0, 1.0, 1.0],
                'slots': [slots[0], slots[1], slots[3], slots[2]]}
    if shader == 'diff_2clr_spec_2' and len(slots) >= 4 and min(slots[:4]) >= 0 and params:
        # (2026-12-13, disassembled: two-colour tents and awnings) t0 x P[0].z x lerp(t0 x palette B, palette A, mask.r)
        return {'mode': 'palette', 'src0': 16, 'src1': 16, 'mask': None, 'lm': 20 if stride >= 24 else None, 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': [1.0, 1.0], 'tint0': [params[0][2]] * 3, 'tint1': [1.0, 1.0, 1.0],
                'slots': slots[:2], 'palette_slot': slots[2], 'palette2_slot': slots[3]}
    if shader in ('diff_clr_spec_2', 'barr_shad_diff_clr_spec_2') and len(slots) >= 3 and min(slots[:3]) >= 0 and params:
        # palette-tinted props (tyre walls, wall pieces; disassembled): t0 * P[0].z * lerp(t0, palette, mask.a), t0 at UV 16
        # * P[0].xy, the paint mask (slot 1) at UV 16, the palette colour per instance (fm3_track_export: tint1)
        return {'mode': 'palette', 'src0': 16, 'src1': 16, 'mask': None, 'lm': 20 if stride >= 24 else None, 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': [1.0, 1.0], 'tint0': [params[0][2]] * 3, 'tint1': [1.0, 1.0, 1.0],
                'slots': slots[:2], 'palette_slot': slots[2]}
    if shader in ('shldr_blnd_diff_spec_vclr_rndm_3', 'shldr_diff_spec_vclr_rndm_2', 'shldr_diff_spec_vclr_1') and slots and slots[0] >= 0 and params \
            and stride >= 28:
        # the GP's run-off areas and verges (all three disassembled, 2026-12-12; no recipe before: the bare texture, without the
        # gain near white, its light at a wrong UV). base = lerp(t0, t0 turned by an angle, a random map) against visible tiling,
        # x the vertex colour x a gain; _rndm_3: x lerp(1, lerp(P[3], 1, skids), the vertex colour's alpha), the skid marks
        if shader == 'shldr_diff_spec_vclr_1':
            return {'mode': 'rndm', 'src0': 16, 'src1': 16, 'mask': None, 'lm': 24, 'vclr': True, 'vclr_at': 20,
                    'scale0': list(params[0][:2]), 'scale1': [1.0, 1.0], 'scale2': [1.0, 1.0], 'rot': [0.0] * 4,
                    'tint0': [params[0][2]] * 3, 'tint1': [1.0, 1.0, 1.0], 'slots': [slots[0]] * 4}
        three = shader == 'shldr_blnd_diff_spec_vclr_rndm_3'
        q = params[1:] if three else params
        n = 4 if three else 3
        if len(slots) >= n and min(slots[:n]) >= 0 and len(params) >= (5 if three else 2) and stride >= (32 if three else 28):
            return {'mode': 'rndm', 'src0': 16, 'src1': 20 if three else 16, 'mask': None, 'lm': 28 if three else 24, 'vclr': True,
                    'vclr_at': 24 if three else 20, 'scale0': list(q[0][:2]), 'scale1': list(q[1][:2]),
                    'scale2': list(params[4][:2]) if three else [1.0, 1.0], 'rot': [q[0][2], 0.0, 0.0, 0.0],
                    'tint0': [params[0][i] * q[0][3] for i in range(3)] if three else [q[0][3]] * 3,
                    'tint1': list(params[3][:3]) if three else [1.0, 1.0, 1.0],
                    'slots': list(slots[:3]) + [slots[3] if three else slots[0]]}
    if shader == 'road_blnd_spec_2' and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 3 and stride >= 20:
        # Motegi's oval (disassembled, 2026-12-12; no recipe before: the bare grain, 6x too bright): grain g (slot 0) at world
        # (x, z) x P[1].x, v (slot 1) at the lightmap's UV 16 x P[1].yz: lerp(g x P[0], g + P[2], v), as road_blnd_2
        return {'mode': 'road1', 'src0': 'xz', 'src1': 16, 'mask': None, 'lm': 16, 'vclr': False,
                'scale0': [params[1][0]] * 2, 'scale1': list(params[1][1:3]), 'tint0': list(params[0][:3]),
                'tint1': list(params[2][:3]), 'slots': slots[:2]}
    if shader == 'shldr_road_blnd_2' and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 2 and stride >= 20:
        # RoadAmerica's shoulders (disassembled, 2026-12-12): g (slot 0) at world (x, z) x P[0].x, v (slot 1) at UV 16: lerp(g, g x P[1], v)
        return {'mode': 'blend', 'src0': 'xz', 'src1': 'xz', 'mask': 16, 'lm': 16, 'vclr': False,
                'scale0': [params[0][0]] * 2, 'scale1': [params[0][0]] * 2, 'tint0': [1.0, 1.0, 1.0],
                'tint1': list(params[1][:3]), 'slots': [slots[0], slots[0], slots[1]]}
    if shader in ('shldr_blnd_uv2_spec_3', 'shldr_blnd_uv2_spec_clipped_3') and len(slots) >= 3 and min(slots[:3]) >= 0 \
            and len(params) >= 3 and stride >= 28:
        # Amalfi's and Silverstone's verges (disassembled, 2026-12-12): lerp(A, B x P[1], v); A (slot 0) at UV 16 x P[0].xy, B (slot 1)
        # at UV 16 x P[2].xy, v (slot 2) at UV 20
        return {'mode': 'blend', 'src0': 16, 'src1': 16, 'mask': 20, 'lm': 24, 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': list(params[2][:2]), 'tint0': [1.0, 1.0, 1.0],
                'tint1': list(params[1][:3]), 'slots': slots[:3]}
    if shader == 'shldr_blnd_skid_spec_4' and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 3 and stride >= 32:
        # the Benchmark track's shoulders (disassembled, 2026-12-12): b = lerp(A, B, v.a), A / B (slots 0 / 1) at UV 20 x P[1].xy / P[2].xy,
        # v (slot 2) and the skids s (slot 3) at UV 24; lerp(b x P[0], b, s) x vertex colour (16)
        return {'mode': 'skid4', 'src0': 20, 'src1': 24, 'mask': None, 'lm': 28, 'vclr': True, 'vclr_at': 16,
                'scale0': list(params[1][:2]), 'scale1': list(params[2][:2]), 'tint0': list(params[0][:3]),
                'tint1': [1.0, 1.0, 1.0], 'slots': slots[:4]}
    if shader in ('terr_2_blnd_spec_vclr_3', 'terr_2_blnd_spec_vclr_norm_3') and len(slots) >= 3 and min(slots[:3]) >= 0 \
            and len(params) >= 3 and stride >= 32:
        # (disassembled, 2026-12-12) lerp(A x vertex colour, B x lerp(1, P[2], its alpha), v); A at UV 16 x P[0].xy, B at UV 24 x P[1].xy,
        # v at UV 28, the vertex colour at 20
        return {'mode': 'blend', 'src0': 16, 'src1': 24, 'mask': 28, 'lm': 28, 'vclr': True, 'vclr_at': 20,
                'scale0': list(params[0][:2]), 'scale1': list(params[1][:2]), 'tint0': [1.0, 1.0, 1.0],
                'tint1': list(params[2][:3]), 'slots': slots[:3]}
    if shader == 'shldr_blnduv2_spec_vclr_mix_4' and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 5 and stride >= 32:
        # (disassembled, 2026-12-12) b = lerp(A, A1 turned by P[0].z, v.b) x vertex colour + its alpha x P[2]; lerp(b, B x P[3], v.r);
        # A, A1 at UV 20 x P[0].xy, v at UV 24 x P[1].xy, B at UV 20 x P[4].xy, the vertex colour at 16
        return {'mode': 'vclrmix', 'src0': 20, 'src1': 24, 'mask': None, 'lm': 28, 'vclr': True, 'vclr_at': 16,
                'scale0': list(params[0][:2]), 'scale1': list(params[1][:2]), 'scale2': list(params[4][:2]),
                'rot': [params[0][2], 0.0, 0.0, 0.0], 'tint0': list(params[2][:3]), 'tint1': list(params[3][:3]), 'slots': slots[:4]}
    if shader in ('shldr_blnd_spec_vclr_mix_3', 'terr_blnd_spec_vclr_mix_3') and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 4 \
            and stride == (32 if shader.startswith('terr') else 28):
        # CrownJewel's grass verges (2026-12-13, disassembled): the same with v at the lightmap's UV 24, x P[1] for the vertex alpha's colour,
        # B x P[2] at P[3].xy x UV 20, or x UV 28 (the terrain: rot[1] = 1). Until then A against B alone: no vertex colour, too green
        te = shader.startswith('terr')
        return {'mode': 'vclrmix', 'src0': 20, 'src1': 24, 'mask': 28 if te else 24, 'lm': 24, 'vclr': True, 'vclr_at': 16,
                'scale0': list(params[0][:2]), 'scale1': [1.0, 1.0], 'scale2': list(params[3][:2]),
                'rot': [params[0][2], 1.0 if te else 0.0, 0.0, 0.0], 'tint0': list(params[1][:3]), 'tint1': list(params[2][:3]), 'slots': slots[:4]}
    if shader == 'shldr_blnd_2uv_spec_vclr_3' and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 4 and stride >= 32:
        # CrownJewel's rumble strips (disassembled, 2026-12-12): lerp(A x vertex colour + its alpha x P[1], B x P[2], v); A (slot 0)
        # at UV 20 x P[0].xy, B (slot 1) at UV 24 x P[3].xy, v = slot 2 at the lightmap's UV 28, the vertex colour at 16
        return {'mode': 'vclr2uv', 'src0': 20, 'src1': 24, 'mask': 28, 'lm': 28, 'vclr': True, 'vclr_at': 16,
                'scale0': list(params[0][:2]), 'scale1': list(params[3][:2]), 'tint0': list(params[1][:3]),
                'tint1': list(params[2][:3]), 'slots': list(slots[:3])}
    if shader == 'shldr_blnd_spec_vclr_dualmix_4' and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 5             and stride >= 28:
        # LeMans' verges and run-offs (disassembled, simplified): lerp(A * P[0], B * P[3], v) * vertex colour; A (slot 0) at
        # UV 20 * P[1].xy, B (slot 2) at UV 20 * P[4].xy, v = slot 3's green at UV 24 (also the lightmap's), the vertex
        # colour (ARGB) at byte 16. (The game also mixes each layer with a copy at a rotated UV by an offset map, slot 1,
        # against visible tiling: left out.)
        return {'mode': 'dualmix', 'src0': 20, 'src1': 20, 'mask': 24, 'lm': 24, 'vclr': True, 'vclr_at': 16,
                'scale0': list(params[1][:2]), 'scale1': list(params[4][:2]), 'tint0': list(params[0][:3]),
                'tint1': list(params[3][:3]), 'slots': [slots[0], slots[2], slots[2], slots[3]]}
    if ROAD3.match(shader) and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 3 and stride >= 20:
        # road_3clr_blnd_2 (MapleValley's asphalt; disassembled): grain t0 at world (x, z) * P[1].x, v = t1.rgb * t1.a
        # (slot 1 at UV 16 * P[1].yz, the lightmap's UV); albedo = grain * P[0] + v * (grain + P[2] - grain * P[0]): dark
        # asphalt (P[0] 0.15) with lighter patches; drawn as the bare grain it was a garish leaf-litter picture
        return {'mode': 'road3', 'src0': 'xz', 'src1': 16, 'mask': None, 'lm': 16, 'vclr': False,
                'scale0': [params[1][0]] * 2, 'scale1': list(params[1][1:3]), 'tint0': list(params[0][:3]),
                'tint1': list(params[2][:3]), 'slots': slots[:2]}
    if BLEND3.match(shader) and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 2 and stride >= 28:
        # terr_blnd_spec_norm_5 (AmalfiGP's cliffs and slopes; disassembled from TERR_BLND_SPEC_NORM_5.fxobj): v = the
        # blend value texture (slot 2) at UV byte 20; albedo = lerp(lerp(A, B, v.g), C, v.b) * v.r * P[0].rgb * P[2].z,
        # A (slot 0) at UV 16 * P[1].x, B (slot 1) at UV 20 * P[1].y, C (slot 3) at UV 16 * P[1].z; the lightmap at 24
        # (slot 4, the normal map: 2026-12-01 evening, its in-race variant (with sunDir) lights the terrain through it:
        # run in fir_vs with AmalfiGP's captured constants, the diffuse light changes by ~0.75 x the change of N.L from the
        # flat normal (below the lightmap gate; a specular term above it, left out). The normal map at UV 16 x P[2].y;
        # blend mode 9's relief term, fm3_blend.gdshaderinc)
        # (2026-12-13: P[2].z in the terrain's shader only; the shoulders' (shldr_) does not read it and their files have 0 there: 61 groups of
        # rock, grass and cement on Amalfi and AmalfiGP were black)
        z = params[2][2] if len(params) > 2 and shader.startswith('terr') else 1.0
        r = {'mode': 'blend3', 'src0': 16, 'src1': 20, 'mask': 20, 'lm': 24, 'vclr': False,
             'scale0': [params[1][0]] * 2, 'scale1': [params[1][1]] * 2, 'scale2': [params[1][2]] * 2,
             'tint0': [params[0][i] * z for i in range(3)], 'tint1': [1.0, 1.0, 1.0],
             'slots': [slots[0], slots[1], slots[2], slots[3]]}
        if len(slots) >= 5 and slots[4] >= 0 and len(params) > 2:
            r['slots'].append(slots[4])
            r['nrm_scale'] = float(params[2][1])
            r['relief'] = 0.75
        return r
    if shader == 'shldr_blnd_spec_2' and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 2 and stride >= 24:
        # verges as a detail product (Catalunya, Suzuka, LeMans, Autopark; SHLDR_BLND_SPEC_2.fxobj disassembled,
        # 2026-12-01): A (slot 1, Blend_A) at UV 20 x P[1].xy times B (slot 0, Blend_B) at the lightmap's UV 16 x P[0].xy,
        # x P[0].z, x the lightmap. No recipe before: slot 0 alone. (2026-12-12: the two UVs were swapped: byte 16 is the one
        # within 0..1 in all 349 meshes; Catalunya's kerbs had stripes of 2.1 m for the game's 1.0 and a light running off)
        return {'mode': 'mul2', 'src0': 20, 'src1': 16, 'mask': None, 'lm': 16, 'vclr': False,
                'scale0': list(params[1][:2]), 'scale1': list(params[0][:2]), 'tint0': [params[0][2]] * 3,
                'tint1': [1.0, 1.0, 1.0], 'slots': [slots[1], slots[0]]}
    if shader in ('shldr_blnd_spec_uv2_5', 'shldr_blnd_spec_5') and len(slots) >= 5 and min(slots[:5]) >= 0 \
            and len(params) >= 4 and stride >= 28:
        # the Nordschleife's verges (SHLDR_BLND_SPEC_UV2_5.fxobj disassembled, 2026-11-30): lerp(lerp(A, B, Blend_A.a), C,
        # Blend_B.a); base UV byte 16, second UV byte 20, the lightmap's 24. A (slot 0) at base * P[0].xy; B (slot 1) at
        # rot(base * P[0].xy, P[0].z); Blend_A (slot 2) at rot(second * P[1].xy, P[0].w); C (slot 3) at
        # rot(base * P[2].xy, P[1].z); Blend_B (slot 4) at rot(second * P[3].xy, P[1].w) (angles in radians)
        # (shldr_blnd_spec_5, 2026-12-01: the same code, Blend_B at the lightmap's UV (interpolator 6) instead of the second
        # UV: MapleValley, the Nordschleife, the GP; uv23.zw = Blend_B's UV in blend mode 20)
        return {'mode': 'shldr5', 'src0': 16, 'src1': 20, 'mask': 24 if shader == 'shldr_blnd_spec_5' else 20, 'lm': 24,
                'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': list(params[1][:2]), 'scale2': list(params[2][:2]),
                'scale3': list(params[3][:2]), 'rot': [params[0][2], params[0][3], params[1][2], params[1][3]],
                'tint0': [1.0, 1.0, 1.0], 'tint1': [1.0, 1.0, 1.0], 'slots': slots[:5]}
    if shader in ('road_diff_spec_ovly_blur_detailscale_2', 'shldr_diff_spec_ovly_vendor_2') and len(slots) >= 2 \
            and min(slots[:2]) >= 0 and params and len(pairs) >= 1:
        # Amalfi's other overlay shaders (disassembled 2026-12-01: the same overlay code as road_diff_spec_ovly_2, other
        # coordinates): the road's blur_detailscale: t0 at world (x, z) x P[0].x, t1 at the lightmap's UV x P[0].yz;
        # the vendor shoulder: t0 at UV x P[0].xy, t1 at world (x, z) x P[0].z. No recipe before: t0 alone (286 + 340
        # meshes on AmalfiGP / Amalfi)
        # (stride 20: one UV pair, byte 16, the lightmap's too; until 2026-12-03 those meshes got no recipe: Positano's
        # road drawn as its overlay texture alone, stretched streaks where the game has smooth asphalt)
        lmp = pairs[1] if len(pairs) > 1 else pairs[0]
        if shader.startswith('road_'):
            return {'mode': 'ovly', 'src0': 'xz', 'src1': lmp, 'mask': None, 'lm': lmp, 'vclr': False,
                    'scale0': [params[0][0]] * 2, 'scale1': list(params[0][1:3]), 'tint0': [1.0, 1.0, 1.0],
                    'tint1': [1.0, 1.0, 1.0], 'slots': slots[:2]}
        return {'mode': 'ovly', 'src0': pairs[0], 'src1': 'xz', 'mask': None, 'lm': lmp, 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': [params[0][2]] * 2, 'tint0': [1.0, 1.0, 1.0],
                'tint1': [1.0, 1.0, 1.0], 'slots': slots[:2]}
    if OVLY.match(shader) and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 2 and len(pairs) >= 2:
        # road_diff_spec_ovly_2 (AmalfiGP's cobbles; disassembled from the game's own ROAD_DIFF_SPEC_OVLY_2.fxobj,
        # tools/fm3_trackshader.py): an overlay blend, t0 (c120 = P[0]: UV0 * xy) and t1 (c121 = P[1]: the lightmap's UV
        # * xy): t1 < 0.5 ? 2 t0 t1 : 1 - 2 (1 - t0)(1 - t1); then x lerp(c247, c248, lightmap) as every lit surface
        return {'mode': 'ovly', 'src0': pairs[0], 'src1': pairs[1], 'mask': None, 'lm': pairs[1], 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': list(params[1][:2]), 'tint0': [1.0, 1.0, 1.0],
                'tint1': [1.0, 1.0, 1.0], 'slots': slots[:2]}
    if CURB.match(shader) and len(slots) >= 2 and min(slots[:2]) >= 0 and len(pairs) >= 2 and params:
        # shldr_road_blnd_spec_3 (curbs, painted run-off; captured, ps aa004de7): t0 at UV0 * lerp(P[0].rgb, 1, t1.g at
        # UV1); the lightmap on UV1
        return {'mode': 'curb', 'src0': pairs[0], 'src1': pairs[1], 'mask': None, 'lm': pairs[1], 'vclr': False,
                'scale0': [1.0, 1.0], 'scale1': [1.0, 1.0], 'tint0': list(params[0][:3]),
                # (tint1.x: the highlight's power P[1].z, draw_frag.glsl MODE 6, 2026-12-16)
                'tint1': [params[1][2] if len(params) >= 2 else 1.0, 1.0, 1.0],
                'slots': slots[:2]}
    if __import__('fm3_tex').FM4 and shader == 'shldr_blnd_spec_deposit_5' and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 2:
        # (FM4 only, 2026-12-16) TopGear's grass (SHLDR_BLND_SPEC_DEPOSIT_5.fxobj disassembled): lerp(Blend_A at UV x c0.yz, Blend_B at
        # UV x c1.xy, the part's own blend map (slot 2) at the lightmap's UV), then lerp to a deposit texture by a height map and the
        # vertex alpha (not drawn here), x the vertex colour x c0.x, x light. No recipe before: Blend_A alone at UV x 1, one grass
        # texel stretched over metres (the lawn flat: luminance std 5.3 where Silverstone's verges have 15.9)
        return {'mode': 'blend', 'src0': 16, 'src1': 16, 'mask': 'uv1', 'lm': 'uv1', 'vclr': False,
                'scale0': [float(v) for v in params[0][1:3]], 'scale1': [float(v) for v in params[1][:2]],
                'tint0': [float(params[0][0])] * 3, 'tint1': [1.0, 1.0, 1.0], 'slots': slots[:3]}
    if __import__('fm3_tex').FM4 and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 3 and (
            (shader == 'road_blnd_diff_spec_trilin_3' and stride == 24) or (shader == 'rdedg_blnd_diff_spec_bump_4' and stride == 36)):
        # (FM4 only, 2026-12-16) FM4's road shaders carry FM3's road_blnd_diff_spec_3 values in other places. Disassembled (the track
        # zip's shaders\track\ROAD_BLND_DIFF_SPEC_TRILIN_3.fxobj, fm3_trackshader.py --all): samplers s0 Road, s1 BumpBlend, s2 Skids;
        # colour = (Road + c1) x BumpBlend terms x lerp(c0, 1, Skids) x lerp(c247, c248, lightmap), the road at UV x c2.x x c2.y, the
        # bump also at c2.z: FM3's road3x with P[0] the skids' tint (TopGear 0), P[1] the asphalt's add (0.06), P[2] the scales
        # (0.55, 1, 0.3) (CrownJewel's FM3 road: P[0] scales (0.65, 5, 0.3), P[1] add 0.294, P[2] tint 0.204). Slot 1 (BumpBlend) is a
        # white 4 x 4, slot 2 the per-part skid picture (1024 x 1024 grey tyre streaks, mean 0.82; CrownJewel's 0x278 0.81). The edges
        # (rdedg_..._bump_4) by the same values: P[0] = (1, 1, 0.55, 0.3), P[1] = 0 the tint, P[2] = 0.06 the add, the skids in slot 2.
        # Before: the generic road recipe at P[1].x = 0.0595 (the asphalt 9x too coarse: stones 4-7 px at 10-30 m), and FM3's edge
        # mapping (the asphalt at 1 / m, the asphalt as its skids). Drawn as the FM3 road (blend mode 31).
        trilin = shader == 'road_blnd_diff_spec_trilin_3'
        if trilin:
            return {'mode': 'road3x', 'src0': 16, 'src1': 20, 'mask': 20, 'lm': 20, 'vclr': False, 'scale0': [1.0, 1.0], 'scale1': [1.0, 1.0],
                    'tint0': list(params[1][:3]), 'tint1': list(params[0][:3]),
                    'rot': [float(params[2][0]) * float(params[2][1]), float(params[2][1]), float(params[2][2]), 0.0],
                    'slots': [slots[0], slots[2], slots[1]]}
        # the edges (RDEDG_BLND_DIFF_SPEC_BUMP_4.fxobj): s0 Shoulder at UV x c0.xy, s1 Road at c0.z, s2 Skids, s4 BumpBlend at v x c3.z;
        # c1 the skids' tint, c2 the road's add. The shine (FM3: P[0].w, P[3].x) not traced: c3.x and CrownJewel's power 10
        if len(slots) < 5 or slots[4] < 0 or len(params) < 4:
            return None
        return {'mode': 'road3x', 'src0': 16, 'src1': 24, 'mask': 20, 'lm': 24, 'vclr': False, 'scale0': list(params[0][:2]),
                'scale1': [1.0, 1.0], 'tint0': list(params[2][:3]), 'tint1': list(params[1][:3]), 'add0': [float(params[3][0]), 10.0, 0.0],
                'rot': [float(params[0][2]), float(params[3][2]), float(params[0][3]), 1.0], 'slots': [slots[1], slots[2], slots[4], slots[0]]}
    if shader in ('road_blnd_diff_spec_3', 'road_blnd_diff_spec_unlit_3') and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 3 and stride == 32:
        # (2026-12-13, disassembled: CrownJewel's and Fujimi's road; blend mode 31) R the asphalt at world x / z x P[0].x, S the skids at
        # the lightmap's UV (20), B the bump picture at UV 16 x (1, P[0].y) (.a) and at world x / z x P[0].z (.g):
        # g = (R + P[1]) (1 - (1 - B.a) S.a) (1 - (1 - B.g) S.a); colour = g lerp(P[2], 1, S) x light x n.sun (the first only). Until then
        # S x 0.34 x R / its mean, fitted
        return {'mode': 'road3x', 'src0': 16, 'src1': 20, 'mask': 20, 'lm': 20, 'vclr': False, 'scale0': [1.0, 1.0], 'scale1': [1.0, 1.0],
                'tint0': list(params[1][:3]), 'tint1': list(params[2][:3]),
                'rot': [float(params[0][0]), float(params[0][1]), float(params[0][2]), 2.0 if 'unlit' in shader else 0.0], 'slots': slots[:3]}
    if shader == 'rdedg_blnd_diff_spec_bump_4' and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 4 and stride == 36:
        # (the same road's edges, disassembled) with the shoulder (slot 2) at UV 16 x P[0].yz and e = B.r at UV 20 x (1, P[3].y): the road's
        # g x B.a e^3 (1 - (1 - B2.g) S.a), colour = lerp(shoulder B.a, road, e) x light x lerp(1, n.sun, e). slots: road, skids, bump, shoulder
        return {'mode': 'road3x', 'src0': 16, 'src1': 24, 'mask': 20, 'lm': 24, 'vclr': False, 'scale0': list(params[0][1:3]),
                'scale1': [1.0, 1.0], 'tint0': list(params[1][:3]), 'tint1': list(params[2][:3]), 'add0': [float(params[0][3]), float(params[3][0]), 0.0],
                'rot': [float(params[0][0]), float(params[3][1]), float(params[3][2]), 1.0], 'slots': [slots[0], slots[1], slots[3], slots[2]]}
    if ROAD_DIFF.match(shader) and len(slots) >= 2 and min(slots[:2]) >= 0 and params:
        # (FM4, 2026-12-16) road_blnd_diff_spec_trilin_3 (TopGear's runway) has P[0] = (0, 0, 0, 1) and the world scale in
        # P[1] = (0.0595, 0.0595, 0.0529): P[0].x gave scale 0, the asphalt read at one texel (a flat road)
        fm4_trilin = shader.startswith('road_blnd_diff_spec_trilin') and len(params) >= 2 and params[0][0] == 0.0 \
            and __import__('fm3_tex').FM4
        return {'mode': 'road', 'src0': 'xz', 'src1': 20 if stride >= 28 else pairs[0], 'mask': None, 'lm': None,
                'vclr': False, 'scale0': [params[1][0] if fm4_trilin else params[0][0]] * 2, 'scale1': [1.0, 1.0], 'tint0': [1.0, 1.0, 1.0], 'tint1': [1.0, 1.0, 1.0],
                'slots': slots[:2]}
    if shader == 'rdedg_blnd_diff_opac_3' and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 4 \
            and len(pairs) >= 2:
        # road edges with an opacity map (Suzuka, NurburgringF1; RDEDG_BLND_DIFF_OPAC_3.fxobj disassembled, 2026-12-01):
        # the road_blnd_2 colour g x P[0] + v x (g + P[2] - g x P[0]), g = the grain (slot 0) at world (x, z) x P[1].x,
        # v = the blend value (slot 1) at the lightmap's UV x P[1].yz; opacity = slot 2 at the second UV x P[3].xy
        # (its red). Blend mode 22 (road1o). No recipe before: the grain alone, opaque
        return {'mode': 'road1o', 'src0': 'xz', 'src1': pairs[0], 'mask': pairs[1], 'lm': pairs[0], 'vclr': False,
                'scale0': [params[1][0]] * 2, 'scale1': list(params[1][1:3]), 'scale2': list(params[3][:2]),
                'tint0': list(params[0][:3]), 'tint1': list(params[2][:3]), 'slots': slots[:3]}
    if shader == 'rdedg_ovly_blnd_diff_spec_3' and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 3 \
            and len(pairs) >= 2:
        # Amalfi's road edges (RDEDG_OVLY_BLND_DIFF_SPEC_3.fxobj disassembled, 2026-12-01): m = lerp(A, B, V.a), then the
        # overlay of V.rgb on m (as road_diff_spec_ovly_2); A (slot 0) at UV x P[0].xy, B (slot 1) at the same UV x
        # P[1].xy, V (slot 2) at the second UV x P[2].xy. Blend mode 23 (edgeovly). No recipe before: A alone
        return {'mode': 'edgeovly', 'src0': pairs[0], 'src1': pairs[0], 'mask': pairs[1], 'lm': pairs[-1], 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': list(params[1][:2]), 'scale2': list(params[2][:2]),
                'tint0': [1.0, 1.0, 1.0], 'tint1': [1.0, 1.0, 1.0], 'slots': slots[:3]}
    if shader in ('rdedg_blnd_diff_spec_decal_high_6', 'rdedg_blnd_diff_spec_decal_low_6') and len(slots) >= 5 and min(slots[:5]) >= 0 \
            and len(params) >= 5 and stride == 28:
        # LeMans' striped shoulders (2026-12-14, disassembled; blend mode 32, where the two recipes below left the paint out): the road r at
        # world x / z, the paint d laid over it, r + add + (d - r) d.a, against the sand by V.r. high: sand = slot 0 at UV 16 x P[1].xy x
        # P[0], road = slot 2 x P[1].w + P[3], paint = slot 3 at UV 20 x P[4].xy, V.r the road's share; low: road = slot 0 x P[1].x + P[0],
        # paint = slot 1 at UV 16 x P[1].yz, sand = slot 2 at UV 20 x P[3].xy x P[2], V.r the sand's
        hi = 'high' in shader
        return {'mode': 'decal6', 'src0': 16, 'src1': 20, 'mask': 24, 'lm': 24, 'vclr': False,
                'scale0': list(params[1][:2]) if hi else list(params[1][1:3]), 'scale1': list(params[4][:2]) if hi else list(params[3][:2]),
                'tint0': list(params[0][:3]) if hi else list(params[2][:3]), 'tint1': list(params[3][:3]) if hi else list(params[0][:3]),
                'rot': [params[1][3] if hi else params[1][0], 0.0 if hi else 1.0, 0.0, 0.0],
                'slots': [slots[2], slots[0], slots[4], slots[3]] if hi else [slots[0], slots[2], slots[4], slots[1]]}
    if shader in ('rdedg_blnd_diff_spec_high_4', 'rdedg_blnd_diff_spec_decal_high_6') and len(params) >= 2 \
            and len(pairs) >= 2 and len(slots) >= (5 if shader.endswith('_6') else 4):
        # LeMans' road edges, the high-detail kinds (RDEDG_BLND_DIFF_SPEC_HIGH_4 / _DECAL_HIGH_6.fxobj disassembled,
        # 2026-12-01): lerp(A x P[0], B + P[3], V.r) x the lightmap; A (slot 0) at the first UV x P[1].xy (mixed in the
        # game with a rotated copy by an offset map, slot 1: left out, as dualmix), B (slot 2) at world (x, z) x P[1].w
        # (+ P[3]: add1; _6 also lays a road decal, slot 3 at the second UV, over B: left out), V
        # (slot 3 / 4) at the lightmap's UV. The blend mode. No recipe before: A alone
        k = [slots[0], slots[2], slots[4] if shader.endswith('_6') else slots[3]]
        if min(k) >= 0:
            return {'mode': 'blend', 'src0': pairs[0], 'src1': 'xz', 'mask': pairs[-1], 'lm': pairs[-1], 'vclr': False,
                    'scale0': list(params[1][:2]), 'scale1': [params[1][3]] * 2, 'tint0': list(params[0][:3]),
                    'tint1': [1.0, 1.0, 1.0], 'add1': list(params[3][:3]) if len(params) >= 4 else [0.0] * 3,
                    'slots': k}
    if shader in ('rdedg_blnd_diff_spec_low_4', 'rdedg_blnd_diff_spec_decal_low_6') and len(params) >= 3 \
            and len(pairs) >= 2 and len(slots) >= (5 if shader.endswith('_6') else 4):
        # LeMans' road edges, the low kinds with an offset map (RDEDG_BLND_DIFF_SPEC_LOW_4 / _DECAL_LOW_6.fxobj
        # disassembled, 2026-12-01): low_3's lerp(A + P[0], B x P[2], V.r) x the lightmap; A (slot 0) at world (x, z) x
        # P[1].x; B at UV x P[1].yz (low_4: slot 1, the first UV) / x P[3].xy (_6: slot 2, the second UV; a road decal,
        # slot 1 at the first UV, over A: left out); the rotated copy of B by the offset map left out; V (slot 3 / 4) at
        # the lightmap's UV. The blend mode. No recipe before: A alone
        six = shader.endswith('_6')
        k = [slots[0], slots[2] if six else slots[1], slots[4] if six else slots[3]]
        if min(k) >= 0 and (not six or (len(params) >= 4 and len(pairs) >= 3)):
            return {'mode': 'blend', 'src0': 'xz', 'src1': pairs[1] if six else pairs[0], 'mask': pairs[-1],
                    'lm': pairs[-1], 'vclr': False, 'scale0': [params[1][0]] * 2,
                    'scale1': list(params[3][:2]) if six else list(params[1][1:3]), 'tint0': [1.0, 1.0, 1.0],
                    'tint1': list(params[2][:3]), 'add0': list(params[0][:3]), 'slots': k}
    if shader == 'rdedg_blnd_diff_spec_low_3' and len(slots) >= 3 and min(slots[:3]) >= 0 \
            and len(params) >= 3 and len(pairs) >= 2:
        # road edges, the low-detail kind (Fujimi, LeMans; RDEDG_BLND_DIFF_SPEC_LOW_3.fxobj disassembled, 2026-12-01):
        # lerp(A + P[0], B x P[2], V) x the lightmap; A (slot 0) at world (x, z) x P[1].x, B (slot 1) at UV x P[1].yz,
        # V (slot 2) at the lightmap's UV. The blend mode (+ P[0]: add0). No recipe before: A alone
        # (P[0] added to A since 2026-12-01 evening, add0: not small at all on Fujimi, 0.19 on a grain of mean 0.125;
        # without it the shoulder came out 78 / 70 / 68 against the game's 136 / 126 / 123)
        return {'mode': 'blend', 'src0': 'xz', 'src1': pairs[0], 'mask': pairs[-1], 'lm': pairs[-1], 'vclr': False,
                'scale0': [params[1][0]] * 2, 'scale1': list(params[1][1:3]), 'tint0': [1.0, 1.0, 1.0],
                'tint1': list(params[2][:3]), 'add0': list(params[0][:3]), 'slots': slots[:3]}
    if EDGE.match(shader) and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 4 and len(pairs) >= 3:
        return {'mode': 'edge', 'src0': 'xz', 'src1': 16, 'mask': 20, 'lm': 24, 'vclr': False,
                'scale0': [params[0][0]] * 2, 'scale1': [1.0, 1.0], 'scale2': list(params[3][:2]),
                'tint0': [1.0, 1.0, 1.0], 'tint1': [1.0, 1.0, 1.0], 'slots': slots[:4]}
    if MIX.match(shader) and len(slots) >= 4 and min(slots[:4]) >= 0 and len(params) >= 4 and stride >= 28:
        # hw0/hw1 = base layer, hw2 = channel mask (red = second layer), hw3 = second layer at P[3].xy; UV0 at byte 20
        # (16 = vertex colour), mask and lightmap at 24 (0..1 per patch; the Ladera tree garden's islands)
        return {'mode': 'mix', 'src0': 20, 'src1': 20, 'mask': 24, 'lm': 24, 'vclr': False,
                'scale0': list(params[0][:2]), 'scale1': list(params[3][:2]), 'tint0': [1.0, 1.0, 1.0],
                'tint1': [1.0, 1.0, 1.0], 'slots': [slots[0], slots[3], slots[2]]}
    if shader in ('road_blnd_2', 'shldr_blnd_2') and len(slots) >= 2 and min(slots[:2]) >= 0 and len(params) >= 3:
        # (shldr_blnd_2, 2026-12-01: the same code, SHLDR_BLND_2.fxobj disassembled: the GP, Motegi, NewYork, RoadAtlanta)
        # (disassembled, ROAD_BLND_2.fxobj) grain g (slot 0) at world (x, z) * P[1].x, the value v (slot 1) at UV 16 *
        # P[1].yz: g * P[0] + v * (g + P[2] - g * P[0]) (CrownJewel: P[0] 0, P[2] 0.1; Motegi: 0.16, 0; before, the
        # captured-frame fit v * 0.34 * g / mean(g) for all, Motegi's road far too light)
        return {'mode': 'road1', 'src0': 'xz', 'src1': 16, 'mask': None, 'lm': None, 'vclr': False,
                'scale0': [params[1][0]] * 2, 'scale1': list(params[1][1:3]), 'tint0': list(params[0][:3]),
                'tint1': list(params[2][:3]), 'slots': slots[:2]}
    if PAINT.match(shader) and len(slots) >= 3 and min(slots[:3]) >= 0 and len(params) >= 5:
        # painted asphalt (kerb stripes, pit markings; SHLDR_4CLR_BLND_MASK_2.fxobj disassembled, 2026-11-26): the grain
        # g (slot 0) at world (x, z) * P[1].x; the paint mask (slot 1) at UV 16 * P[3].xy, its red channel (P[1].y == 0)
        # or green; the blend value v (slot 2, rgb) at the lightmap's UV * P[5].xy. g' = g + mask * P[2] (the paint is
        # added to the grain: the asphalt shows through it), colour = g' * P[0] + v * (g' + P[4] - g' * P[0]), x the
        # lightmap. (Until then a fitted flat paint colour over the mask's alpha: clean, too bright stripes.)
        return {'mode': 'paint4', 'src0': 'xz', 'src1': 16, 'mask': 'uv1', 'lm': None, 'vclr': False,
                'scale0': [params[1][0]] * 2, 'scale1': list(params[3][:2]),
                'scale2': list(params[5][:2]) if len(params) > 5 else [1.0, 1.0],
                'tint0': list(params[0][:3]), 'tint1': list(params[4][:3]), 'tint2': list(params[2][:3]),
                'chan': float(params[1][1]), 'slots': slots[:3]}
    if ROAD.match(shader) or PAINT.match(shader):
        if len(slots) < 2 or min(slots[:2]) < 0 or len(params) < 2:
            return None
        r = {'mode': 'road', 'src0': 'xz', 'src1': 16, 'mask': None, 'lm': None, 'vclr': False,
             'scale0': [params[1][0], params[1][0]], 'scale1': [1.0, 1.0], 'tint0': [1.0, 1.0, 1.0],
             'tint1': [1.0, 1.0, 1.0], 'slots': slots[:2]}
        if PAINT.match(shader) and len(params) > 2:
            c = [v * 0.75 for v in params[2][:3]]
            sat = (max(c) - min(c)) / max(max(c), 1e-6)
            r.update(mode='paint', tint1=[min(1.0, c[i] + SHEEN[i] * sat) for i in range(3)])
        return r
    return None
