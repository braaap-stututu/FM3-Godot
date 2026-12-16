# Forza AI racing lines across FM2 / FM3 / FM4 (2026-12-17)

The user's expectation: "the CPU driver racing lines should be easily convertible between Forza games". Measured:
**no conversion is needed at all**: FM2, FM3 and FM4 keep their AI track data in the same files with the same layout.

## The files (`Media\AI\Tracks\<track>_<NN>[_R].<ext>`, NN = the layout = `Ribbon_NN`)

All four kinds are "MLPData" files: a text header of `name:type:count:?:offset` lines between `MLPDataStart:` and
`MLPDataEnd:`, then big-endian arrays at those byte offsets (`tools/fm3_ailines.py read_mlp` reads any of them).

| ext | fields (in order) | what |
|---|---|---|
| `.geo` | iCRC (6 u32), iLength, iType, fWaypointX / Y / Z, fNormalX / Y / Z, fLeftWallChi, fRightWallChi, fChiOptimal, fLeftCurbChi, fRightCurbChi | the track's centre line every 2 m (x, z as the game's x, -glTF z; height), its normals, the walls', kerbs' and the optimal line's offsets across the track (chi) |
| `.irt` | trackName, m_iLastWrittenSegment, m_iLastWrittenColumn, m_iColumns, line_int_N / line_float_N ... | the AI's per-segment table (not decoded further) |
| `.seg` | iNumSegments, iTrackLength, iStart, iApex, iEnd, iLength, fPeakCurvature, iTurnType, ... | corners: start / apex / end, curvature, type |
| `.pit` | TrackName, TrackData, pitentrancespline, pitexitspline, pitin, pitout, pitabort, pitparkin1, ... | the pit lane (not every layout has one) |

## FM3 vs FM4 vs FM2 (compared field list by field list, and byte for byte)

- **Field layout**: identical in all three games for all four kinds (the header field names and types, in order;
  only the counts and offsets differ per track).
- **FM4 vs FM3**, the 336 files both games have: **304 byte-identical**; the other 32 (13 `.geo`, 13 `.irt`, 6 `.seg`:
  Le Mans 01, Motegi 00, Mugello 00, Nürburgring F1 06, Road America 00, Silverstone 00, Sunset Infield 00, ...) have
  the same layout with retuned data (the tracks' geometry changed in FM4).
- **FM4-only**: 112 files for alps (+ layouts 03-05), hockenheim, indi (Indianapolis), infin (Infineon), topgear (+ 08-10),
  homespace02 / 03 / 04 / 07 / 13 / 20 — already in FM3's format.
- **FM2 vs FM3**: 170 shared files, 84 byte-identical (Laguna Seca's `.geo`: the same points to the millimetre,
  FM2-IMPORT.md). FM2 has no track FM3 lacks.

So an FM4 track's AI data can be copied into FM3 as it is; what remains for driving an FM4 track in the actual game
is the track itself (models, collision `.col`, `.pvs`, TrackSettings, shaders, the database rows naming the track and
its layouts): FM4-IMPORT.md's differences table (the `.pvs` version 27, model version 6, `.stx` streaming) and the
user's note (`FM4-3 backport.txt`: "different trackbin variances ... to match the lighting & lightbox").

## For the viewer

`python tools/fm3_ailines.py <Media\AI\Tracks> <out.json>` reads FM4's folder unchanged (the HUD map's outline in
glTF space: (X, -Y)); e.g. `python tools/fm3_ailines.py "<FM4 Media>\AI\Tracks" out\imports\world\fm4_ailines.json`.
Checked: `out/imports/world/fm4_ailines.json` (122 layouts) and Top Gear's `TopGear_00.geo` against our FM4 Top Gear
export: of 287 points (every 5th), **100 %** lie over a triangle of the scene within 1 m of its height (vertical ray; median
height difference 0.08 m): the AI line, the scene's axes and the track's geometry agree without any conversion.

