# An FM4 track in the actual FM3 game: feasibility (2026-12-17, first study)

The user's idea (also the FM3 repo's NOTES.md "FM4 content in FM3", agreed direction) and their note
`G:\claude code projects\FM4-3 backport.txt` (console modders have backported FM4 content to FM3: car vertex shaders
need converting, tracks "different trackbin variances ... to match the lighting & lightbox"). Nothing has been run in
the game yet; this is what the files say, measured, and the plan.

## How a mod reaches the game (FM3 recomp, `src/kernel/imports_io.cpp`, `zip_overlay.cpp`)

- Loose files: `<user>\mods\<mod>\game\<path>` opens instead of `game:\<path>` (mods in name order, the last wins);
  `<user>\mods\<group>@<variant>` only when `FM3_MOD_<GROUP>=<variant>` / settings.ini `mod_<group>` names it: a
  test mod can stay off by default (`FM3_MOD_FM4TRACK=sebring` through `bg_run.ps1 -Env`).
- Members of the game's zips: `<user>\mods\<mod>\game\Media\Tracks\<track>\bin.zip\<member>` replaces or adds that
  member (a patched copy of the zip in `<user>\cache\overlay`).
- Hash checks of replaced listed files are switched off (`ModsUnhashReplacedFiles`). Q9 re-signing of protected files
  (`gamedb.slt`, some `.ini`) is not ported: a track that replaces an existing one needs no database change.
- `FM3_TRACE_FILES=1` logs the files the game opens; `mods:` lines name each replaced file.

## What a track is, FM3 vs FM4 (Sebring in both games, byte compared)

| file | FM3 | FM4 | conversion |
|---|---|---|---|
| `Media\AI\Tracks\*.geo / .irt / .seg / .pit` | MLPData | the same format; 304 of 336 shared files byte-identical | none (FORZA-AILINES.md) |
| `Ribbon_NN\<t>_track_NN.col` (collision) | header 0x0e, 0x0c | the same header words; sizes within 0.3 % | none expected (unverified past the header) |
| `Ribbon_NN\<t>_track_NN.crowd` | version 2 | version 2 (fewer people) | none expected |
| `Ribbon_NN\collobjs.xml`, `preracecams.xml`, `tracksegcams.xml` | XML | XML (FM4 more cameras) | none expected |
| `Ribbon_NN\<t>_NN.pvs` | version 24, 56-byte instances | **27**, 68-byte instances, extra header word, movable list after three u16 vectors (FM4-IMPORT.md) | **rewrite to 24** (layout known: `fm3_pvs.py` reads both) |
| `bin.zip` models `*.rmb.bin` | version 4 | **6**; otherwise parsed by the same code; vertex strides mostly 36 (FM3 24 / 28) | version word; whether FM3's renderer takes the strides / vertex declarations: **test** |
| `bin.zip` textures `.bix` | `BIX0` | `BIX1` (format word bits 8-15 = 0x7f) | header rewrite |
| `bin.zip` `.stx.bin` (lightmap atlases) | 28-byte fix-up records | extra 14-byte 0x0070 entries | **rewrite the table** (layout known: `fm3_tex.load_stx`) or test whether FM3's loader copes |
| `bin.zip` shaders `shaders\track\*.fxobj` | FM3's | FM4's own: the same constant names (c247 / c248 V2LightmapColor, c223 / c224 RoadSpecular, c250 sunDir) plus FM4's (c214 SunGainScale, c222 SkyScale); **linear light, sqrt at the end** | keep FM4's shaders with FM4's (linear) TrackSettings values: the package is self-consistent; FM3 must set the FM4-only constants (else their defaults: SunGainScale (0, 10000, 0.7, 0.2), SkyScale (1, 0, 0, 1)) |
| `TrackSettings.xml` | | 30 keys FM3 lacks (`filmicTone`, `imageBasedLighting`, `SkyboxIndex`, `sunGainScale`, `TrackSkyColor` ...); 12 FM3 keys missing (`ToneMappingLevels`, `TrackLumLimits`, `cubeSkyGain`, the dof set ...) | **add FM3's missing keys** (from the FM3 track being replaced: the exposure would otherwise run on defaults); the extra keys are presumably ignored: test |
| `staticcarcubemap.xpr` | DXT5 cube | format 54 (HDR 2_10_10_10) | keep FM3's (the replaced track's) or convert |
| `<t>_ribbonNN.sh` | none | new in FM4 (image-based lighting probes) | not needed by FM3 |
| sky | `<t>out.sky.rmb.bin` | numbered models `SKY_<t>_NNN` placed by the `.pvs`, one per `SkyboxIndex` | leave only the index's one placed (in the `.pvs` rewrite) |
| database | | | none when replacing an existing track (its name, layouts and ribbons stay FM3's) |

## Plan (smallest steps first; FM3 booted hidden through bg_run, a test profile)

1. **Overlay sanity**: a mod variant with FM3's own Sebring files copied unchanged (loose `.pvs` and one zip member):
   the `mods:` lines show them, a race starts.
2. **FM4 Sebring over FM3 Sebring** (the same track and layouts: isolates the format questions): the AI files and
   `.col` / `.crowd` first (expected to work as they are), then the `.pvs` rewritten to 24, then `bin.zip` (v6 models,
   BIX1 -> BIX0, `.stx` tables, FM4 shaders, FM4 TrackSettings + FM3's missing keys).
3. **An FM4-only track** (Hockenheim or Top Gear) in the place of an FM3 track with the same number of layouts,
   AI files copied as they are; then the database rows for its own name (needs Q9 re-signing in the recomp).

Tools to come: `tools/fm4in3_pvs.py` (27 -> 24), `fm4in3_zip.py` (members rewritten into a mod folder),
`fm4in3_mod.ps1` (build the mod variant, boot hidden, collect the log and a screenshot).
