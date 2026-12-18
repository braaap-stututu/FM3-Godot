# FM3's menus in Godot

Started 2026-12-18 (the user: "recreate the game's menus"; both the game's own menus drawn by Godot and pure-Godot
menus, to compare later). The game's menus are **Anark Gameface** scenes: `Media/UI/scenes/ui4/<name>.{fbf,bsg,bgf}`
(115 screens: popups, car / track select, calendar, livery editor, HUD, pause, post-race ...), textures
`Media/UI/Textures/**.xds` (4152), vector fonts `Media/UI/Fonts/*_vector_aa.dt` (tools/fm3_vfont.py, 2026-12-04),
text from the string tables (`Media/StringTables/EN/*.str`).

Tools: `tools/fm3_anark.py` (parse; `--check <dir>`; `--export <Media> out/menus [scenes]` -> `out/menus/scenes/<name>.json`
+ `out/menus/tex/**.png`), `godot/menus/anark_scene.gd` (the runtime: builds a scene, plays slides, fires events),
`godot/menus/anark_render.gd` (offline picture: `-- out/menus <png> <scene>... [--time ms] [--slide scene/comp=slide@ms]
[--event scene:EVENT] [--play ms] [--size WxH]`; scenes stack in the order given).

## Formats (all big-endian; decoded from the files, every one of the 115 parses to its last byte)

**Keys.** Property / object / event names are hashed: `h = (h + c) * 65599` over the bytes (mod 2^32), and a key is
`(type tag << 27) | (h & 0x7ffffff)`; tag 1 int, 3 float, 4 bool, 5 string index (components store floats under other
tags: decode by name). The runtime's property names are in the executable (`position.x`, `opacity`, `diffuse.r`,
`textstring`, `horzalign`, ...; the list is in fm3_anark.PROP_NAMES).

**.fbf (objects + meshes).** u32 0x3EE, u32 count; objects: u32 type, u32 id, string name, then by type: 3 layer (6
floats), 6 light (u32 + 25 floats), 2 camera (16 floats), 4 model (u32 mesh, f32), 5 material (diffuse rgba, emissive
rgb, opacity, 9 floats, u32 owner model id, 8 u32 (blend?)), 7 image (u32 owner material id, path `GAME:\MEDIA\UI\
TEXTURES\...TGA` = the .xds, 24 floats (UV transform), 5 u32), 1 text (u32, u32, string text, 2 floats, string font,
u32 size, 7 u32, u8), 0 group (nothing). Then the meshes: u32 n, u32 index-descriptor bytes, u32 data bytes; n vertex
descriptors of 0x60 (u32 vertex count, ..., bounds, u32 offset | 3, u32 0x10000002 | bytes, u32 index descriptor
offset), index descriptors of 0x24 (u32 count, 0x20000002 = 16-bit, ..., u32 offset, u32 bytes), the data: vertices of
32 bytes (position, normal, uv as floats), u16 indices.

**.bsg (scene tree).** Header (u32 0x01040000, 'FGBkranA', u32 node count, u32 resources, u32 bytes), 96-byte nodes:
i32 parent (node index), u32 id, u8 kind (1 group, 2 model, 3 camera, 4 light, 5 text, 8 layer), position, rotation,
scale, (3 floats), bounds min / max, opacity, 8 flag bytes; then the resources (u32 id, u8 kind). The node values are
the defaults; the .bgf stores only what differs.

**.bgf (logic).** Header at 0x10: u16 3, u32, u16 1280, u16 720, u8, u32, u8, u32 100, u32 object count, 18 u32
counts (C[5] strings, C[7] tracks), 6 u32, u32 string bytes + the strings (u32 length + bytes). Then sections, each
with a u32 byte size:
- records: name key, i32 parent (record index), u32 id (= the .fbf/.bsg id; 0 = UIContract), u8 kind (1 node, 2
  camera, 3 light, 4 text, 5 material, 6 image, 7 component, 8 contract), u8; a component: u8 slide count, u32
  duration; then u32 n + n (key, value) master properties.
- id lists: (component id, n, ids) groups.
- animation tracks: u32 record, u32 property key, u8 1, u8, u16 n keys; key = u32 time ms, f32 value, u32, f32 c1,
  u32, f32 c2 (cubic Bezier in value between this key and the next).
- commands: per owner record: u32 record, u32 n events; event: key, u32 n; command: u32 target record, u32, u32
  command key (`COMMAND_GOTOSLIDENAME`, `COMMAND_SETPROPERTY`, one rarer), u32 argument key (slide / property), u32
  value. Commands are numbered in file order; an event has one command per slide it is live on.
- a u32-sized block (empty so far).
- slides: per component (its Master Slide first, then the others): name[20], u8 flags, u32 start, u32 end, u32 n,
  u32, u8, u32, u32 m + m x (u8 on, u8, u16 command index); n - 1 entries: u32 record, u8, u32 n + (key, value)
  overrides, u32 n + (u16 flags, u16 index): flags 0 / 1 = an animation track (master-owned / the slide's own),
  0x100 | x = a command made live by this slide.

**Semantics (as built in anark_scene.gd).** Space: x right, y up, z in, 1 unit = 1 pixel of 1280 x 720 at z 0,
orthographic camera at z -600 (fov 60, clip 10 .. 100000). Node = T(position) R S T(-pivot); opacity 0..100 times the
parent's; colours 0..255. A component plays one slide: values = .bsg defaults < record master properties < Master
Slide entry < current slide entry < its tracks at the slide time < setproperty overrides. Slide flags: 0x1 plays,
0x8 holds at the end (else loops), 0x10 fires onSlideExit at the end. The game drives a screen by firing contract
events (FOCUS, BLUR, SHOW, HIDE, INTRO, ... ~1400 kinds of use) and setting contract properties (texts, images).

## What the game does (the probe, 2026-12-18)
`FM3-ReGPU recomp/src/hooks/anark_probe.cpp` (FM3_ANARK_LOG=<file>, FM3_ANARK_NAMES=1) logs every queued event and
every command the runtime runs, per presentation (one per loaded screen); decode the hashes with
`out/menus/names.json` (all scenes' names; written by the export check in this session). Runs: `work/anark_probe_run.ps1`
(boot to environment select, step, track select), `work/anark_fir_run.ps1` (+ a fir capture of the environment select
at Sega GT Course 13: `work/fir/menu-envselect.fir`, 220 draws, 12 textures). Found:
- The runtime: command executor sub_82722598 (r3 presentation, r4 = 20-byte entry: target object, command hash, arg,
  value, types, flags), queue drain sub_827231A8 / sub_827232A0, name hash sub_826FD0C0. Targets are object pointers.
- The background (100) is never sent to another Scene slide: it stays on MAIN_MENU. Its events before environment
  select: HIDE_CAREER_BAR, HIDE_HOME_BUTTON, RESET_FADE, HIDE_MESSAGE_BUTTON, the help buttons SHOWN / HIDDEN one by
  one, SCREEN_INTRO, TITLE_INTRO, HIDE_FOOTER, FADE_IN, SHOW_FOOTER, TITLE_INTRO.
- Environment select (122): each ENVIRONMENT_LIST_ITEM gets FOCUS / BLURRED and SHOWN / HIDDEN (at the list's first
  entry items 1-3 are HIDDEN), the list FIRST_ITEM_FOCUSED; a step right: NEXT_SEL, NEXT_SEL_FOCUSED,
  FIRST_ITEM_UNFOCUSED. The runtime issues COMMAND_GOTONEXTSLIDE at a play-through slide's end (flag 0x10).
- Events on a component run the commands of its contract record (kind 8, the record after it); scene events the
  Scene's UIContract. anark_render.gd: `--event scene:EVENT` or `scene:COMPONENT.EVENT`.

## The Godot-driven front end (2026-12-18, `menus.cmd`)
`godot/menus/frontend.gd`: FM3's environment select (100 + 122) run by Godot: the game's event sequence (the probe),
the venues from the game's database (`tools/fm3_frontend_data.py <Media> out/menus` -> `out/menus/frontend.json`: 25
venues of disc 1 with names, places, flags, logos, pictures, layouts; disc 2 / DLC venues not merged yet), Left / Right
browse (ENVIRONMENT_LIST NEXT_SEL / PREV_SEL, the items FOCUS / BLURRED / SHOWN / HIDDEN, the logos rebound after the
300 ms slide), `set_text` / `set_image` bind the slots. `-- --shot <png> --steps N` renders offline. Result (venue 23,
Tsukuba): flag, place, name, layout count, the track picture and the list's logos (neighbours faded) as the game shows
them; the game's own fonts.

**Matched to the game (2026-12-18 noon, `out/menus/frontend.png` against `pick-env.png`):** header, screen title,
left pane, footer, help bar (A SELECT, B BACK), both list arrows, the focused item's yellow reticle, the picture
unveiled. What it took:
- **Draw order** (the capture, per draw: `work/fir/menu-envselect.fir`, fir_vs on the menu vertex shader): depth test
  GREATER with reversed depth; the game draws front to back (the background's GREYBAR, Anark z 8, first; its
  white_background, z -2, last), so the larger Anark z is on top and an equal one keeps the first drawn. Per scene.
- **Slide membership:** an object the Master Slide lists is on every slide, unless another slide of the component lists
  it too: then only there (the background's HIDE_FLASHING_BUG, a white panel at z 20, is Master + GROUP_EDITOR; Fade_Out
  Master + UPGRADES; none of them is drawn on the environment select).
- **The background's slide:** COMMON (its first slide, MAIN_MENU, sets HEADER's opacity 0). The probe shows no
  gotoslide for the Scene itself: the game sets it directly.
- **Image UV transforms** (the .fbf image record: a 3x4 matrix, then rotation (deg), position u v, scale u v at 16..20;
  the logic animates positionu / positionv / scaleu): texcoord = S * R(rot) * (uv + position), then v -> 1 - v (fits
  all six masks and the picture exactly). The intro wipes slide reticle_gradient (alpha 0 -> 240 along u, clamped)
  off; they end transparent. The Master Slide's own tracks (flag 0, owned by no other slide) play on every slide.
- **The tree file's rotations are radians** (the logic's degrees): the PREV arrow is NEXT turned by -pi.
- **Texts:** size x 1.34 (the game's "tracks", size 14, is 49.5 px wide at 720p), vertalign 1 = centred. The game sets
  TEXT_SCREEN_TITLE, the help labels (records "Text"), the B button picture and the help buttons' x (B at +102 px
  after "SELECT"); TEXT_CAR_NAME empty.
- **Open:** the game's pink tint on the title, the header's bottom line and the grey bar (a theme colour the game sets
  at run time), disc 2 / DLC venues in the list.

**Game-driven mode (2026-12-18, found):** the queue's command targets are runtime object pointers (objects of varying
size: 48-1864 bytes apart), not record indices, and the screens' texts (venue names, layout counts) never pass the
queue (no string argument in a whole menu run). Mirroring the running game's menus therefore needs a hook on the
runtime's evaluated objects (per drawn object: its record, world matrix, opacity, text, texture) or on its text / image
setters, streamed like the live mirror: next step for (a).

## The pure-Godot environment select (2026-12-18, `pure-menus.cmd`)
`godot/menus/pure_frontend.gd`: the same screen built from Godot drawing calls instead of the game's Anark scene, from
the same data (frontend.json: venues, logos, flags, pictures, layouts), laid out in the game's 1280 x 720 units
(measured on its picture) scaled by the window's height: texts (system Helvetica / Arial, condensed for the title and
help bar) and lines drawn at the window's resolution, sharp at any size (`out/menus/pure_1440.png`); wider screens get
more of the list. The list slides under the fixed yellow reticle (0.3 s, as the game's NEXT_SEL), the arrows fade at
the ends, and the layouts' names, lengths and laps stand beside the picture (the game shows them on the next screen).
Left / Right browse, Enter picks, Esc quits; `-- --shot <png> --steps N` renders offline. The two versions side by side:
`menus.cmd` (the game's own scene, its bitmap fonts and 720p layout scaled) and `pure-menus.cmd` (Godot's).

## Digital dashboards (the same format, 2026-12-18)
`Media/DigitalGauges/Dash_<car>/dash_<car>.{fbf,bsg,bgf}` (263 with disc 2 and the DLC; all parse). A text object
carries two strings: the literal text ("228") and a string-table reference (`main:IDS_...`); one is usually empty.
The UIContract lists the dash's slots (names from the executable): `BOOLEAN_<X>_EXISTS`, `TEXT_<X>` /
`CONTROL_PROGRESS_BAR_<X>` = the object's path (`parent.Layer.MFD_SQUARE.Group.TEXT.TEXT_SPEED_DATA`), ranges
(`LONG_MAX_TACH` 12000, `LONG_MAX_SPEED`, `FLOAT_MAX_FUEL`, ...), units (`LIST_SPEED_UNIT`); X = SPEED, TACH, GEAR, FUEL,
BOOST, lap times, RACE_POSITION, CURRENT_LAP, ABS / STM / TCS lights, SHIFT_LIGHTS, CLOCK, oil, water, G. A bar is a
component with a PROGRESS slide (METER_TACH 2000 ms: the value is the slide time), the lights ON / OFF slides, the
shift lights PROGRESS + FLASH. 113 of the 165 cars without needles have a dash. **Open:** the cockpit's
`digital_gauge` part (ARX-01b: 24,185 vertices, UVs -417..12 x 0..488) takes the dash picture through a mapping not in
the car's files (shader constants): an in-car capture of a dash car shows it. **Measured (2026-12-18,
`work/fir/dash-arx02a.fir`, `work/dash_fir_run.ps1`: ARX-02a in-car at Road Atlanta):** the dash scene is drawn
first (draws 24-61, the menu shaders) into a 512 x 288 target (the whole 1280 x 720 scene scaled), resolved (event 62),
and sampled by one cockpit draw (seq 1235, vs 618013738ec64643 / ps 0bee33bf9e5b3e3c: tfetch t2 x c116.x x c197.x),
14 vertices (9354-9367 of the part's stream), texture coordinates u 0.214-0.790, v 0.295-0.683 = dash pixels
x -365..365, y +148..-131 (the LCD shows the middle of the scene). The vertex shader takes the UV as a 16-bit signed
normalised fetch (fmt 26, offset 5) through c254 = (0.5, 0, 1, 3). The library's `digital_gauge` part mixes 0..1 UVs with
values like 865 / -644 (part of its UV stream mis-decoded): match those 14 vertices to the library mesh, then use the
game's transform. 23 of this frame's dash draws are its texts, bars and lights. Then: the dash scene in a SubViewport,
driven from the stream (speed, rpm, gear, place, lap), as that part's texture.

**In the live viewer (2026-12-18 afternoon):** `world_view.gd` `_dash_attach` gives a cockpit's
`cockpit_<car>_cockpit_digital_gauge-*` surface the car's dash SubViewport (menus/anark_dash.gd) through its own UV0
(the 14 vertices' half2 UV0 at byte 8 are exactly the capture's u 0.214-0.790, v 0.295-0.683: no transform), unshaded,
times 0.7 (the game's pixel shader: the dash x c116.x 0.7 x c197.x 1.0, capture draw 1235; measured in-car 0.73:
the game's LCD (29, 152, 162) against ours (45, 206, 221); FM3_DASH_K); `_dash_tick` feeds it each frame
like the HUD (speed, rpm, redline, gear, place, laps, lap times). Only the player's dash is drawn (FM3_DASH_ALL=1 every
car's; FM3_DASH=0 none). Checked live (ARX-02a, Road Atlanta in-car, `live_steer.ps1 -Index 23 -CarSteps 12 -Views 5`,
`out/live/steer/dash_pair.png`): speed, gear, LAP 0/2, PLACE 8/8, TCS / ABS / STM and the colour as the game's. Open:
the 7-segment texts are smaller than the game's (measured on the capture's dash draws, fir_vs boxes in the 512 x 288
target: the speed digit 39 px tall vs our 27, the gear 55 vs 35: not one factor, so a per-object size we do not read
yet; the panels, crops and labels sit at the game's boxes to the pixel; our text scale 1.34 = points to pixels, 4/3), the tach's yellow idle segments and its rpm marker are missing.

## State (2026-12-18)
- Parsing complete for all three files of all 115 screens (only one rare command kind and some unknown property
  names left).
- Godot: environment select (122) over the background (100) renders in the right layout (lines, columns, logo box,
  title texts, track picture, help button at the game's pixels); compared with the game's screenshot
  `FM3-ReGPU recomp/out/perf/tour/dlcscan/pick-env.png`.
- Draw order: Anark lists front first (reverse tree order is the default in anark_scene.gd; ANARK_ORDER=depth
  sorts by z). Slide membership: an object exists only on the slides that list it (and the Master Slide's).
- **Open (next for the menus):** the background still draws PRESENTATION_VIEW / FADE_IN's white panels and big Forza
  logo over its header: read the order, blending and which of them the game really draws from the fir capture
  (per draw: textures, RB_BLENDCONTROL, screen box; the register events are separate from the draw records).
- Open: intro masks drawn as white veils (material blend fields not decoded), the header bar (100's HEADER
  component) not shown, the game's fonts (Label3D placeholder: next, the vector glyphs from fm3_vfont), text box
  units, image UV transforms, data from the game (texts, logos).
- Next: the game-driven mode (hooks in the recomp: which scenes are up, events fired, contract properties set;
  streamed like the live mirror) and the Godot-driven front end (Godot fires the events itself).
