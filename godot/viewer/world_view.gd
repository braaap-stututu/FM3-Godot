extends SceneTree
# Loads a fir_world.py glTF at run time, looks through its capture_camera and saves one picture.
#   Godot_v4.7.2-stable_win64.exe --path frame-ir/godot -s res://viewer/world_view.gd -- --gltf <file> --out <png> [--size 1280x720] [--textured | --lit] [--triple layout.json] [--fly]

var _out := ""
var _frames := 0
var _scene: Node
var _cam: Camera3D
var _cam_near_base := -1.0  # (the scene camera's own near plane; in-car views use 5 cm: _update_live_cars)
var _wheel_log_ms := 0  # (FM3_WHEEL_LOG=1 debug)
var _wheel_log_basis := Basis()
var _sky_nodes := []  # the sky dome's meshes: kept on the camera (_process)
var _flare_mats := []  # the sun glow's materials (fm3_sunflare.gdshader; _setup_sunflare)
var _flare_nodes := []  # their meshes (_flare_cull)
var _sky_dy := float(_ev("FM3_SKY_DY")) if _ev("FM3_SKY_DY") != "" else 0.0  # (tests: the dome moved up / down, m)
var _triple_layout := ""  # --triple <layout.json>: three screens (core/triple_view layout), stitched side by side
var _screens := []
var _msaa := 0  # --msaa 2|4|8 on the screens
var _fly := false  # --fly: interactive free camera (WASD, Q/E down/up, hold right mouse to look, Shift fast, Ctrl slow, Esc quits)
var _fly_xf: Transform3D
var _yaw := 0.0
var _pitch := 0.0
var _bench := 0  # --bench N: after the picture, render N more frames and report the frame rate
var _fs_exclusive := false  # (--exclusive-fullscreen)
var _bench_t0 := 0
var _screen_size := Vector2i(1280, 720)
# --live <port>: follow the running game's camera (FM3_LIVE, FM3-ReGPU recomp src/hooks/live_camera.cpp; LIVE.md).
# The window stays open; Tab switches to the next camera director seen (player view, rear-view mirror, ...); Esc quits;
# creating the file <--out>.shot saves the next frame to --out.
var _live_port := 0
var _udp: PacketPeerUDP
var _live_director := 0
var _live_dirs: Array[int] = []
var _dir_vtable := 0  # (the followed director's camera class, from its FM3C packets)
var _live_tab := false
var _live_packets := 0
var _live_last_ms := 0
# Game world -> glTF world for the camera: mirror signs per axis, then the signs for the game camera's right and up.
# Fitted on the frozen grid (tools/live_listen.py --compare grid.gltf, 2026-11-23): FM3's world with z mirrored, the
# F = diag(1, 1, -1) of fm3_track_export.py, and the director's axes as they are (the 180 deg screen turn that
# fir_world.py undoes is in the projection, not the view matrix): 0.000 m, 0.00 deg. --live-axes sx,sy,sz,sr,su overrides.
var _live_axes := PackedFloat32Array([1, 1, -1, 1, 1])
# Cars ("FM3K" datagrams: each car body's world matrix per drawn frame). Half a second after the first, every small
# mesh lying wholly inside a car's box is attached to that car, keeping its offset; from then on it moves with the car.
# So the game must be where the glTF was made (the capture's grid) when the viewer starts following.
var _cars := {}  # car object address -> latest datagram
var _car_seen := {}  # car -> msec of its last "FM3K"
var _car_scene := {}  # car -> its library model's root (hidden while the car is gone, _cars_gone_update)
var _car_first_ms := 0
var _car_attached := false
# (2026-12-05, script cost) The environment read once per name: ~340 reads in the code, many per frame and inside
# per-part loops; the viewer's switches are set before it starts (in one process the game changes only its own
# FM3_FREEZE_TIME / REGPU_* at run time, which the viewer does not read).
static var _ev_cache := {}


# The user's options (2026-12-08): res://viewer/options_default.json, overridden key by key by user://fm3_options.json
# (the user data folder the log names at start); an environment variable, where one is named, wins (tests).
#   mirror_hz: the in-car mirror's view drawn at most n times a second (0: every frame; 60: as the game draws it, in-car
#              +10.7 % fps measured; its view then steps at 60 Hz). FM3_MIRROR_HZ.
#   hud_hz:    the HUD (gauges, map, name tags) updated at most n times a second (0: every frame). FM3_HUD_HZ.
static var _opts_cache := {}


static func _opt(k: String, env_: String = "") -> Variant:
	if env_ != "" and _ev(env_) != "":
		return _ev(env_)
	if _opts_cache.is_empty():
		_opts_cache["_loaded"] = true
		for p in ["res://viewer/options_default.json", "user://fm3_options.json"]:
			if FileAccess.file_exists(p):
				var o = JSON.parse_string(FileAccess.get_file_as_string(p))
				if o is Dictionary:
					_opts_cache.merge(o, true)
		var shown_ := _opts_cache.duplicate()
		shown_.erase("_loaded")
		print("world_view: options %s (yours: %s)" % [str(shown_), ProjectSettings.globalize_path("user://fm3_options.json")])
	return _opts_cache.get(k)


var _f5 := false
var _f6 := false
var _f9 := false


# An option between every frame (0) and 60 Hz (or on_v), kept in user://fm3_options.json with the user's other keys.
func _opt_toggle_hz(k: String, on_v: int = 60) -> void:
	_opt(k)  # (loads the options once)
	var v := 0 if int(_opts_cache.get(k, 0)) > 0 else on_v
	_opts_cache[k] = v
	var mine := {}
	if FileAccess.file_exists("user://fm3_options.json"):
		var o = JSON.parse_string(FileAccess.get_file_as_string("user://fm3_options.json"))
		if o is Dictionary:
			mine = o
	mine[k] = v
	var f := FileAccess.open("user://fm3_options.json", FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(mine, "  "))
		f.close()
	_mirror_last_us = 0
	_hud_last_us = -1000000
	print("world_view: option %s = %d (%s; saved to %s)" % [k, v, ("every frame" if v == 0 else "at most 60 times a second") if k != "cube_step" else ("by refresh rate" if v == 0 else "redrawn every %d m" % v),
		ProjectSettings.globalize_path("user://fm3_options.json")])


static func _ev(k: String) -> String:
	var v = _ev_cache.get(k)
	if v == null:
		v = OS.get_environment(k)
		_ev_cache[k] = v
	return v


var _car_parts := []  # [node, car, offset]
var _live_has_drawn := false  # "FM3V" (the drawn camera) seen: the main view follows only those
const SIGN_SHADER = preload("res://viewer/fm3_sign.gdshader")
const ANIM_SCRIPT = preload("res://viewer/fm3_anim.gd")
var _anim = null  # (fm3_anim.gd: the flags, Ferris wheels)
const RTLIT_SHADER = preload("res://viewer/fm3_rtlit.gdshader")
const PROPS_SCRIPT = preload("res://viewer/fm3_props.gd")
var PROPS_MOVE := _ev("FM3_PROPS_MOVE") != "0"
var _props = null  # (fm3_props.gd: the loose track objects the game has moved)
var _live_frames := []  # the game's last drawn frames: {t (game clock, s), cam, fov, cars: {car: matrix}}
var _track_shadow_color := Color(0.35, 0.35, 0.38)  # the track's ShadowColor (gamma; the cars' drop shadows)
const DROPSHADOW_SHADER = preload("res://viewer/fm3_dropshadow.gdshader")
var _car_inv := {}  # car -> its matrix at attach time, inverted
var _wheels := {}  # car -> its latest four wheel matrices (glTF space)
var _car_prev := {}  # car -> [position (game space), game time]: for its speed
var _car_speed := {}  # car -> speed, m/s (smoothed)
# Lights (2026-11-24). The game lights a car's tail_light meshes by brakeReverseAmount (shader c198) x BrakeColor (the
# material's ShaderSettings: tail_light_lod0 7,0,0); its source per car was not found yet, so: the player's from its own
# brake input ("FM3E" v3, exact), every other car's from its deceleration (over 2.5 m/s2 above walking pace: an
# approximation; engine braking alone stays under it). Reverse lights (reverse_light meshes) when a car moves backwards.
var _car_accel := {}  # car -> acceleration along its path, m/s2 (smoothed)
var _car_back := {}  # car -> true while it moves backwards
var _car_lit := {}  # car -> brake light amount shown (0..1)
var _player_car := 0  # the player's car ("FM3B" v4; 0: not known)
var _player_brake := -1.0  # the player's brake input ("FM3E" v3; -1 = none)
var _car_steer := {}  # car -> its own steering, -1..1 ("FM3B" v2)
var _car_loose := {}  # car -> per wheel (FL FR RR RL) 0 on asphalt .. 1 on gravel ("FM3B" v3: dust)
var _car_brake := {}  # car -> [brake 0..1, msec received] ("FM3B": every car's, from its physics object)
var _light_mats := {}  # car -> [[material, "brake" | "reverse"], ...]
# The live reflection cube is the player's car's only (the game's paint shader picks t6 / t7: the player car's cube,
# rendered every frame around it, or the static one): the other cars reflect the layout's static cube. Before this they
# all reflected the cube rendered at the player's car, wrong place and 128 px: streaks on the Eclipse's doors.
var _car_shader_mats := {}  # car -> its paint / glass ShaderMaterials
var _live_player := -2
const BRAKE_DECEL := 2.5
# Emission at full brake: the game's BrakeColor 7 (HDR), since 2026-12-16; it was 2, fitted by eye while the lens glowed as well. With
# the lens no longer glowing the bulbs shine through it as the game's: New York, brakes held on, R 189 at 2, 238 at 4, 246 at 7 (the
# game's 249). FM3_BRAKE_ENERGY=<k>
const BRAKE_ENERGY := 7.0
static func _brake_energy() -> float:
	return float(_ev("FM3_BRAKE_ENERGY")) if _ev("FM3_BRAKE_ENERGY") != "" else BRAKE_ENERGY
var _gltf_path := ""
var _car_names := {}  # car -> {name, color, metallic} ("FM3N")
var _lib_queued_n := 0
var _library_tried := {}  # cars a library model was tried for
var _library_queue := []  # cars waiting for their library model
var _lib_order_wait := 0
# The in-car view (2026-11-24, capture-free CrownJewel, RB twice): the game shows the outside brighter from the cockpit
# than from the chase camera (sky 209 vs 178; Godot 166 = as in its chase view) and its cabin dark (dash 19; Godot 30):
# its cockpit has no directional light (TrackSettings SHCockpitDir 0) and the view a higher exposure. Cockpit meshes
# sit on their own render layer the sun leaves out, and the exposure rises in-car by IN_CAR_EXPOSURE.
const COCKPIT_LAYER := 8
var CABIN_SUN := _ev("FM3_CABIN_SUN") == "1"  # (opt-in: the cabin's own sun, shadows from the cockpit only; worse in-car, LIVE.md 2026-12-04 night)
# (the game's cockpit light, fm3_cockpit_prt.gdshader: default since 2026-11-28 (with the flat headliner, in-car 16.4 ->
# 14.2); FM3_COCKPIT_PRT=0 the old fitted light, =2 the decoded dash shader for all)
var COCKPIT_PRT := _ev("FM3_COCKPIT_PRT") != "0"
# (2026-12-01) mode 3 by default: the soft PRT-transferred sun x min(shadow, the track's shade under the car); one boot
# each, RoadAtlanta's in-car cabin (crop) 38.5 -> ~29, CrownJewel in-car 10.8 -> 10.4; FM3_COCKPIT_PRT=1 the hard n.l
# sun (mode 1), 2 the decoded dash shader, 4 mode 3 faded on faces turned away (worse)
var COCKPIT_MODE := int(_ev("FM3_COCKPIT_PRT")) if _ev("FM3_COCKPIT_PRT") in ["1", "2", "3", "4", "5"] else (6 if _cabin_have() else 3)
var _prt_logged := false
const CROWD_LAYER := 64  # (the 3D crowd: left out of the live reflection cube)
const STATIC_LAYER := 16  # (the lightmapped track: casts shadows only for the DYNLIT sun)
const DYNLIT_LAYER := 32  # (the track's sun-lit surfaces, fm3_dynlit: lit by their own sun)
# The suns' visibility layers (2026-11-30): the shadowed sun for the main views, a shadowless copy for the side views
# (cube faces, mirror, exposure view; the cameras in the group "fm3_side_view"), _sun_layers.
const SUN_MAIN_LAYER := 1 << 18
const SUN_AUX_LAYER := 1 << 19
const CUBE_SKIP_LAYER := 1 << 17
const HUD_MIRROR_LAYER := 1 << 14  # (the HUD rear-view mirror's panel: the main views only)
const MERGE_CUBE_LAYER := 1 << 15  # (TRACK-MERGE.md hybrid, FM3_MERGE_BAKED=2: the merged meshes, seen by the live cube's cameras only)
const PLAYER_SHADOW_LAYER := 1 << 16  # (the player's body in-car with FM3_CABIN_SUN: the cabin sun's only shadow casters)  # (small track meshes left out of the live reflection cube, _cube_skip_small)
var _sun_layers_on := false


# Every camera's mask for the two suns: the side views see the shadowless one, all others the shadowed one.
var _sun_cams: Array = []
var _sun_cams_on := false


func _sun_layers() -> void:
	if not _sun_layers_on:
		return
	# (2026-12-20: the cameras listed once and as they are made; searching the whole scene for them every 120 frames, twice, was a
	# 4-5 ms script frame three times a second at 360 fps)
	if not _sun_cams_on:
		_sun_cams_on = true
		_sun_cams = root.find_children("*", "Camera3D", true, false)
		node_added.connect(func(n: Node):
			if n is Camera3D:
				_sun_cams.append(n))
	for i in range(_sun_cams.size() - 1, -1, -1):
		if not is_instance_valid(_sun_cams[i]):
			_sun_cams.remove_at(i)
			continue
		var cam_ := _sun_cams[i] as Camera3D
		var m_ := (cam_.cull_mask & ~SUN_MAIN_LAYER) | SUN_AUX_LAYER if cam_.is_in_group("fm3_side_view") else (cam_.cull_mask & ~SUN_AUX_LAYER) | SUN_MAIN_LAYER
		if m_ != cam_.cull_mask:
			cam_.cull_mask = m_
# fm3_dynlit for the track's unlightmapped surfaces with static shadows from a second sun: opt-in (FM3_DYNLIT=1). Measured
# 2026-11-24: offline grid 19.5/18.6/17.6 -> 18.7/18.4/18.2, live 19.9/18.4/18.1 -> 19.1/18.2/18.7 (sunlit walls right,
# blue up), but the viewer 29 -> 23 fps (the static track in the second shadow map); the shader alone without the second
# sun scored the same average as Godot's lighting.
var _import_look = null  # (an import's _track.json when it carries an FM3 track's light: fm3_import.gdshader)
const IMPORT_SHADER := preload("res://viewer/fm3_import.gdshader")
const IMPORT_CUT_SHADER := preload("res://viewer/fm3_import_cut.gdshader")
var DYNLIT := _ev("FM3_DYNLIT") != ""
var DYNLIT_SHADOWS := _ev("FM3_DYNLIT") == "1"  # (2 = the shader on the main sun, no static shadows)
# The exterior model's own cabin seen through the windows (library cars): 1.0 -> 0.5 on 2026-11-25 (the game's rear
# windows read as one dark tint with the seats barely visible; ours showed grey seats framed by the black trim):
# Sebring RSX rear window 14 -> 10.5, CrownJewel CR-X 10.8 -> 11.5, Mazda 19.9 -> 19.7.
# 0.5 -> 0.3 on 2026-12-17 (since the sky formula and the live glass the seats showed through again; chase view, one
# frozen game picture per track, RSX rear window |diff| / brightest tenth vs the game's): Road Atlanta 0.5: p90 28.0,
# 0.3: 22.3, 0.15: 19.3 (game 23.3); Sebring 0.5: 5.0 / 34.0, 0.3: 4.07 / 25.0 (game 24.4).
var CABIN_K := float(_ev("FM3_CABIN_K")) if _ev("FM3_CABIN_K") != "" else 0.3
# (fm3_cockpit.gdshader's light scale; 2026-11-27 evening 1.0 -> 2.5: the cabin had gone ~2.5x darker than the game's
# since its fit (the roof liner 7.8 against 20.0, the dash 8.4 / 26.9); at 2.5 the roof 17.8, the dash 19.0, the CR-X
# in-car view against the game 18.0 -> 16.4 (5: 19.9). Vertical faces stay too dark (A-pillar 2.1 / 14.7).)
const COCKPIT_GAIN := 2.5
# Cockpit mirrors (fm3_mirror.gdshader): one small viewport each, rendered only while the player's car is seen in-car.
const MIRROR_SIZE := Vector2i(512, 256)
# (fitted on the CR-X's middle mirror, live: 30 deg level 37.4, 6 deg up 33.8, 40 deg + 6 up 31.5 mean |diff| in its crop)
const MIRROR_FOV := 40.0  # (vertical degrees of a mirror's picture)
const MIRROR_PITCH := 6.0  # (degrees up from level)
const MIRROR_FAR := 300.0  # (metres: a mirror's far scene is a few pixels; drawn to 2 km, in-car 29 fps, now 30)
# The game's mirrors (2026-11-30, decoded from the CR-X in-car capture: its 384 x 128 rear pass, vc128-131 of the
# track draws): one rear camera for all mirrors, 15 deg vertical x 61.3 horizontal (aspect 4.5 squeezed into 3:1),
# looking exactly opposite the drawn view (its pitch mirrored, same up), from the eye + (0.355 m to the screen's left,
# 0.18 up, 0.55 back); each mirror shows a slice by its UV (MIRROR_U). FM3_MIRROR_GAME=0: the older per-mirror cameras.
const MIRROR_GAME_FOV := 15.0
const MIRROR_GAME_TINT := 1.1  # (fitted on the CR-X's side mirrors: 0.55 41 / 40 against the game's 63 / 66, 0.9 53 / 54, 1.4 67 / 71)
const MIRROR_GAME_SIZE := Vector2i(864, 192)  # (4.5:1 as the game's frustum; ~ the old one 512 x 256 viewport a frame)
const MIRROR_GAME_OFFSET := Vector3(-0.355, 0.183, 0.554)  # (the drawn camera's axes: x right, y up, z back)
const MIRROR_U := {"mirrorLeft": Vector2(0.0, 0.3), "mirrorMiddle": Vector2(0.0, 1.0), "mirrorRight": Vector2(0.7, 1.0)}
var _mirror_game_vp: SubViewport = null
var _mirror_game_cam: Camera3D = null
var _mirror_game_logged := false
var _mirror_last_us := 0
var _mirror_hz_override := -1  # (FM3_MIRRORHZ_TOGGLE)
var _mirror_cam_off := Vector3.INF  # (from the player's middle mirror; INF: MIRROR_GAME_OFFSET, the CR-X's)
# (the rear camera's height over the eye: the CR-X 0.184, the RSX 0.044, not following the glass (0.063 / 0.083): their
# mean; 7 cm off on either, little at a mirror's distances)
const MIRROR_CAM_UP := 0.114
var _mirrors_on := true
var _car_lead := 0.0
var _mirror_turn := 0
var _mirrors := []  # [{mesh, car, centre, normal, radius (mesh space), mat, vp, cam}]
const IN_CAR_EXPOSURE := 1.0  # (was 1.5, fitted before the exposure pass; with the cockpit lum limits 1.0: in-car 29.3 -> 23.2, 2026-11-27)


static func _in_car_exposure() -> float:
	var e := _ev("FM3_IN_CAR_EXPOSURE")  # (tests: the in-car scale)
	return float(e) if e != "" else IN_CAR_EXPOSURE
# The gauges (unshaded, seen in-car only): the game's daylight dials are grey markings (~150) on black; at gain 1 / 1.5
# (the exposure undone) Godot's were white (~250) on grey, cluster p95 165 vs the game's 58. 0.25 fitted on the markings.
const GAUGE_GAIN := 0.25
var _world_env: WorldEnvironment = null
var _base_exposure := 1.0
var _was_in_car := false
var _blur_test := float(_ev("FM3_BLUR_TEST")) if _ev("FM3_BLUR_TEST") != "" else -1.0  # (tests: the wheels as if spinning (1) or still (0): a frozen game has no speed)
var _live_in_car := false  # (the player's car on the fixed cube: the cockpit view)
var _shot_held_since := -1  # (ms: a requested picture waiting for the library cars)
var _shot_settle := 3
var _cars_with_parts := {}  # cars with meshes attached
var _sun_to := Vector3(0, 1, 0)  # towards the sun (glass highlights)
var _car_lamps := {}  # library car stem -> its lamp parameters (<car>_lamps.json; _lamp_settings)
var _carmats := {}  # car mesh node name -> its glass parameters from the game's shader settings (<gltf>_carmaterials.json)
var _needles := {}  # cockpit gauge needle node name -> {pivot, axis, mid, max, gauge, ticks} (<gltf>_needles.json)
var _wheel_inv := {}  # car -> its four wheel matrices at attach time, inverted
var _clock_off := INF  # Godot clock minus game clock (smallest seen)
var _frame_dt := 1.0 / 120.0  # the game's frame interval (smoothed)
var _live_raw := false  # --live-raw: the newest frame, no interpolation
var _live_last_now := 0.0
var _race_started := false  # (the race clock has restarted at the race's start, or the car moves)
var _race_clock := -1.0  # (FM3E v9: the race clock, s; place 1-based; segment; laps counted here)
var _race_hud_time := -1.0  # (FM3E v10: the HUD's race time, s; -1 = not sent)
var _race_hud_ms := 0  # (when it last moved)
var _race_hud_valid := false  # (it has been seen above 0: else the clock is used)
var _game_time := 0.0  # (the crowd's animation clock: stops while the game is paused)
var _arrow_hidden := false  # (the mouse arrow hidden over a running stage B race)
var _race_clock_raw := -1.0  # (the stream's clock as sent; _race_clock adds the pieces of its restarts after the start)
var _race_clock_base := 0.0
var _race_clock_ms := 0  # (when the race clock last moved: it stands still while the game pauses or after the finish)
var _race_place := 0
var _race_segment := -1
var _race_laps := 0
var _race_lap_start := 0.0
var _race_last_lap := -1.0
var _race_best_lap := -1.0
var _gauge_top := 74.0  # (FM3E v11: the gauges' ranges: top speed m/s, fuel left 0..1, boost and its highest, psi)
var _gauge_fuel := 1.0
var _gauge_boost := 0.0
var _gauge_boost_max := 15.0
var _engine_redline := -1.0  # (FM3E: the player's redline, rpm; the HUD's red zone)
var _hud: Control = null  # fm3_hud.gd (live only; FM3_HUD=0: off)
var _cockpit_ids := 0  # (FM3_COCKPIT_ID: the next cockpit surface's id colour)
var _engine_rpm := -1.0  # the player's engine speed ("FM3E"; -1 = none yet): the cockpit tach
# The cockpit steering wheel (--steering-wheel game|input|off, F7 cycles them while running):
#   game  = as FM3 turns it: player 1's steering input x the car's wheel angle (carattribs, STEER_GAME_DEG)
#   input = 1:1 with a real racing wheel: the input x half its lock (wheel_lock, streamed; --wheel-lock DEG for a pad)
#   off   = no steering wheel drawn
const STEER_MODES := ["game", "input", "off"]
var _steer_mode := "game"
var _steer := 0.0  # player 1's steering input, -1..1 ("FM3E" v2)
var _steer_lock := 0.0  # the racing wheel's lock in degrees as the game has it set (0 = no wheel)
var _wheel_lock_arg := 900.0  # --wheel-lock: the lock "input" uses when the game reports no wheel
var _f7 := false
var _live_vtable := 0  # the game's active camera (its vtable, from the drawn-camera datagrams)
var _live_smooth_set := false  # (--live-smooth or FM3_LIVE_SMOOTH given)
var _live_smooth := 1.0  # --live-smooth W: the shown motion averaged over W game frames (0 = off: 8 ms less delay at 60)
var _view_t := 0.0  # the viewer's steadied clock
var _view_dt := 1.0 / 60.0  # the viewer's frame interval (smoothed)
var _game_seq := 0  # the last drawn game frame's number and raw time
var _game_raw := 0.0
var _live_log: FileAccess  # --live-log <csv>: per viewer frame, time and the shown camera and followed car positions
const TripleCameras = preload("res://triple_cameras.gd")
const WATER_SHADER := preload("res://viewer/fm3_water.gdshader")  # the sea (2026-12-01)
const BAKED_SHADER = preload("res://viewer/fm3_baked.gdshader")
# (2026-12-01) the cut-outs (fences, nets, foliage cards) with alpha-to-coverage under MSAA, as the game's alpha to
# mask; FM3_A2C=0: the plain shader (alpha scissor only) as before
const BAKED_CUT_SHADER = preload("res://viewer/fm3_baked_cut.gdshader")
var _a2c := _ev("FM3_A2C") != "0"
# (FM3_CUT_BIAS=<b>: the cut-outs' texture bias, tests; _cutout_tests)
const BAKED_BLEND_SHADER = preload("res://viewer/fm3_baked_blend.gdshader")
const GLASS_SHADER = preload("res://viewer/fm3_glass.gdshader")
const GLASS_OPAC_SHADER = preload("res://viewer/fm3_glass_opac.gdshader")
const SKY_SHADER = preload("res://viewer/fm3_sky.gdshader")  # (the game's sky formula, 2026-12-02)  # (diff_spec_opac_refl_3: see-through glass)
const FM4MAT := preload("res://viewer/fm4_material.gd")
const VINYL_BAKE := preload("res://viewer/vinyl_bake.gd")
const CARPAINT_SHADER = preload("res://viewer/fm3_carpaint.gdshader")
const CARGLASS_SHADER = preload("res://viewer/fm3_carglass.gdshader")
const CARLENS_SHADER = preload("res://viewer/fm3_carlens.gdshader")
const BLEND_SHADER = preload("res://viewer/fm3_blend.gdshader")
const BLEND_ALPHA_SHADER = preload("res://viewer/fm3_blend_alpha.gdshader")


func _init() -> void:
	# (2026-11-30, RENDERER-OPTIMIZATION.md 1.1: the opaque depth prepass draws every opaque mesh a second time on a frame
	# bound by draw submission; our shaders are cheap and nothing needs the prepass (no SSAO / SSR / SDFGI). Off in
	# project.godot; FM3_DEPTH_PREPASS=1 / 0 sets it at run time for A/Bs)
	if _ev("FM3_DEPTH_PREPASS") != "":
		ProjectSettings.set_setting("rendering/driver/depth_prepass/enable", _ev("FM3_DEPTH_PREPASS") == "1")
	var args := OS.get_cmdline_user_args()
	var gltf_path := ""
	var size := Vector2i(1280, 720)
	var no_shadows := false
	var grey_shadow := false
	var id_mode := false  # debug: every mesh instance a unique flat colour; writes <out>.ids.txt (index -> node name)  # debug: one grey lit material everywhere, sun shadows on
	var lit := false  # --lit: materials shaded, a sun with shadows and sky ambient (--sun elevation,azimuth in degrees)
	var look_from := ""  # --look-from x,y,z --look-at x,y,z: render from this camera instead of the glTF's
	var look_at := ""
	var filmic := false  # --filmic: Godot's filmic tone mapper and grade (the look before matching FM3's own)
	var sun_elev := 50.0
	var sun_azim := 30.0
	var textured := false  # --textured: the glTF's own materials, unshaded (no normals yet); else one grey lit material
	var fullscreen := false  # --fullscreen: the window covers the display (borderless)
	var i := 0
	while i < args.size():
		match args[i]:
			"--gltf":
				gltf_path = args[i + 1]; i += 1
				_gltf_path = gltf_path
				var cm_ := gltf_path.get_basename() + "_carmaterials.json"
				if FileAccess.file_exists(cm_):
					var cparsed = JSON.parse_string(FileAccess.get_file_as_string(cm_))
					if cparsed is Dictionary:
						_carmats = cparsed
				var np_ := gltf_path.get_basename() + "_needles.json"
				if FileAccess.file_exists(np_):
					var parsed = JSON.parse_string(FileAccess.get_file_as_string(np_))
					if parsed is Dictionary:
						_needles = parsed
			"--out":
				_out = args[i + 1]; i += 1
			"--size":
				var p := args[i + 1].split("x"); size = Vector2i(int(p[0]), int(p[1])); i += 1
			"--textured":
				textured = true
			"--lit":
				textured = true; lit = true
			"--filmic":
				filmic = true
			"--look-from":
				look_from = args[i + 1]; i += 1
			"--look-at":
				look_at = args[i + 1]; i += 1
			"--fly":
				_fly = true
			"--live":
				_live_port = int(args[i + 1]); i += 1
			"--live-raw":
				_live_raw = true
			"--steering-wheel":  # game | input | off (F7 cycles)
				_steer_mode = args[i + 1]; i += 1
				if not STEER_MODES.has(_steer_mode):
					push_error("--steering-wheel: game, input or off"); _steer_mode = "game"
			"--wheel-lock":  # degrees of real-wheel travel for full steering, for "input" without a wheel in the game
				_wheel_lock_arg = float(args[i + 1]); i += 1
			"--layout":  # the layout (Ribbon_NN) to show of a scene that holds several (<scene>_layouts.json)
				_layout_arg = int(args[i + 1]); i += 1
			"--live-cube":  # the live reflection cube's face size in pixels (0 = the layout's static cube)
				_live_cube_size = int(args[i + 1]); i += 1
			"--mirrors":  # 0 = the cockpit mirrors stay dark glass (no mirror viewports)
				_mirrors_on = args[i + 1] != "0"; i += 1
			"--live-car-lead":  # sample the cars this many ms later than the camera
				_car_lead = float(args[i + 1]) / 1000.0; i += 1
			"--live-cube-faces":  # live cube faces rendered per frame, round-robin (6 = all, every frame)
				_live_cube_faces = clampi(int(args[i + 1]), 1, 6); i += 1
			"--live-cube-msaa":  # MSAA of the live cube's faces (0, 2, 4, 8)
				_live_cube_msaa = int(args[i + 1]); i += 1
			"--live-smooth":  # average the shown motion over this many game frames (0 = off)
				_live_smooth = float(args[i + 1]); i += 1
				_live_smooth_set = true
			"--fps":  # cap the viewer's frame rate (vsync stays on)
				Engine.max_fps = int(args[i + 1]); i += 1
			"--fullscreen":
				fullscreen = true
			"--exclusive-fullscreen":
				# (2026-12-10, tests: the window as it opens on the user's real Eyefinity desktop, where the project's
				# borderless 7680 x 1440 window comes up exclusive fullscreen; the hidden desktop kept it windowed, so the
				# triple's fullscreen path (and its off-centre bug) never ran in the hidden tests)
				fullscreen = true
				_fs_exclusive = true
			"--live-log":
				_live_log = FileAccess.open(args[i + 1], FileAccess.WRITE); i += 1
			"--live-director":
				_live_director = args[i + 1].hex_to_int(); i += 1
			"--live-axes":
				_live_axes = PackedFloat32Array(Array(args[i + 1].split_floats(","))); i += 1
			"--id":
				id_mode = true
			"--grey-shadow":
				grey_shadow = true
			"--no-shadows":
				no_shadows = true
			"--msaa":
				_msaa = int(args[i + 1]); i += 1
			"--bench":
				_bench = int(args[i + 1]); i += 1
			"--triple":
				_triple_layout = args[i + 1]; i += 1
			"--sun":
				var q := args[i + 1].split(","); sun_elev = float(q[0]); sun_azim = float(q[1]); i += 1
		i += 1
	if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_WINDOWED:
		DisplayServer.window_set_size(size)  # (not when started maximized / fullscreen: a restart on another track)
	root.size = size
	if fullscreen:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN if _fs_exclusive else DisplayServer.WINDOW_MODE_FULLSCREEN)
		root.size = DisplayServer.window_get_size()  # (the triple setup reads it at frame 2: the screen, as on the real desktop)
	root.mesh_lod_threshold = 0.0  # full detail: merged meshes span the whole track, their LOD pick would drop parts
	# (tests: FM3_MIPBIAS=<bias>: finer (negative) or coarser texture mips in the main view)
	if _ev("FM3_MIPBIAS") != "":
		root.texture_mipmap_bias = float(_ev("FM3_MIPBIAS"))
	# (tests: FM3_ANISO=2 / 4 / 8 / 16: the main view's anisotropic filtering; the project default is 16x since 2026-12-01, as ReGPU draws)
	if _ev("FM3_ANISO") != "":
		root.anisotropic_filtering_level = {0: Viewport.ANISOTROPY_DISABLED, 2: Viewport.ANISOTROPY_2X, 4: Viewport.ANISOTROPY_4X, 8: Viewport.ANISOTROPY_8X, 16: Viewport.ANISOTROPY_16X}.get(int(_ev("FM3_ANISO")), Viewport.ANISOTROPY_4X)
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	# Textures GPU-compressed (2026-11-24): uncompressed, Ladera's 2,072 textures took ~2.8 GB of video memory (RGBA8 +
	# mips); with FM3 beside it (3.7 GB at 720p) and the desktop (~1.7 GB) the 8 GB RX 6650 XT ran out and the viewer died
	# loading. The glTF is read with its textures left out, then each is decoded, given mipmaps, compressed to BC1 / BC3
	# (as the game keeps them, DXT) and bound to its materials (_bind_textures): nothing uncompressed reaches the GPU.
	# --no-texture-compression = Godot's own loading.
	# (2026-12-16) An import (another game's track) given an FM3 track's sky and light by tools/import_env.py ("env_from" in
	# its _track.json): its opaque surfaces get FM3's lightmap formula with the sun's shadows of its own buildings
	# (fm3_import.gdshader, on the sun-lit surfaces' own sun: DYNLIT_SHADOWS). FM3_IMPORT_LOOK=0: Godot's lighting as before.
	if lit and _ev("FM3_IMPORT_LOOK") != "0" and FileAccess.file_exists(gltf_path.get_basename() + "_track.json"):
		var tj_ = JSON.parse_string(FileAccess.get_file_as_string(gltf_path.get_basename() + "_track.json"))
		if tj_ is Dictionary and tj_.has("env_from"):
			_import_look = tj_
			DYNLIT = true
			DYNLIT_SHADOWS = true
			print("world_view: an import with %s's sky and light: FM3's lightmap formula, its own shadows" % tj_["env_from"])
	var compress_tex := not OS.get_cmdline_user_args().has("--no-texture-compression")
	if compress_tex:
		state.handle_binary_image = 0  # (discard: _bind_textures loads them)
	var t_load := Time.get_ticks_msec()
	if doc.append_from_file(gltf_path, state) != OK:
		push_error("cannot read " + gltf_path)
		quit(1)
		return
	if compress_tex:
		_bind_textures(state, gltf_path)
		print("world_view: textures GPU-compressed, loaded in %.1f s" % ((Time.get_ticks_msec() - t_load) / 1000.0))
	var scene := doc.generate_scene(state)
	# (2026-12-17, IMPORT-INGAME.md) FM3_SCENE_OFFSET=dx,dz (the game's metres): an import moved into the replaced track's
	# area in the game (tools/import_ingame.py --offset) is drawn moved the same (glTF z = -the game's z)
	var off_ := _ev("FM3_SCENE_OFFSET").split_floats(",")
	if off_.size() == 2:
		scene.position = Vector3(off_[0], 0.0, -off_[1])
		print("world_view: scene moved by %s (FM3_SCENE_OFFSET)" % str(scene.position))
	root.add_child(scene)
	_scene = scene
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.75, 0.75, 0.72)
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var meshes := 0
	var baked := 0
	var baked_no_tex := 0
	var glass_set := 0
	var rim_set := 0
	var dynlit_set := 0
	var baked_gain := 1.0  # (the baked shader evaluates FM3's own lightmap formula; 1 = as the game)
	var grey_unshaded := StandardMaterial3D.new()
	grey_unshaded.albedo_color = Color(0.5, 0.5, 0.5)
	grey_unshaded.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	grey_unshaded.cull_mode = BaseMaterial3D.CULL_DISABLED
	var id_lines := PackedStringArray()
	var car_centres := []
	_layout_nodes.clear()
	for n in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		meshes += 1
		if mi.mesh != null and mi.mesh.get_surface_count() > 0:
			var lm0 := mi.mesh.surface_get_material(0)
			if lm0 != null and lm0.has_meta("extras") and lm0.get_meta("extras") is Dictionary 					and (lm0.get_meta("extras") as Dictionary).has("fm3_layouts"):
				_layout_nodes.append([mi, int(lm0.get_meta("extras")["fm3_layouts"])])
			if lm0 != null and lm0.has_meta("extras") and lm0.get_meta("extras") is Dictionary \
					and (lm0.get_meta("extras") as Dictionary).has("fm3_range"):
				var r_: Array = lm0.get_meta("extras")["fm3_range"]
				_lod_nodes.append([mi, float(r_[0]), float(r_[1])])
			if lm0 != null and lm0.has_meta("extras") and lm0.get_meta("extras") is Dictionary \
					and (lm0.get_meta("extras") as Dictionary).has("fm3_beyond"):
				_beyond_nodes.append([mi, float(lm0.get_meta("extras")["fm3_beyond"]), false])
		if id_mode and _ev("FM3_ID_HIDE") != "" and String(mi.name).contains(_ev("FM3_ID_HIDE")):
			mi.visible = false  # (debug: FM3_ID_HIDE=<text> hides meshes whose name contains it, to see what is behind)
			continue
		if id_mode:
			var k := meshes
			var im := StandardMaterial3D.new()
			im.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			im.cull_mode = BaseMaterial3D.CULL_DISABLED
			im.albedo_color = Color8(k & 255, (k >> 8) & 255, 77)
			mi.material_override = im
			id_lines.append("%d %s" % [k, mi.get_parent().name if mi.name.begins_with("Mesh") or mi.name == "" else mi.name])
			continue
		# A wheel's motion-blur meshes (the game's blur_rim / blur_lip ...): faded in with the car's speed when live, so
		# hidden at rest (the grid).
		if _is_blur_wheel(mi):
			mi.transparency = 1.0
		if String(mi.name).begins_with("cockpit_"):
			mi.visible = false  # (the in-car model: shown only in the game's first-person views, live)
		if String(mi.name).begins_with("skydome_"):
			_sky_nodes.append(mi)
		if String(mi.name).begins_with("sunflare_"):
			_setup_sunflare(mi)
			continue
		if String(mi.name).begins_with("prop_") and lit and textured and _ev("FM3_PROP_LIT") != "0":
			# (2026-12-13) lit as the game lights them (fm3_rtlit.gdshader: the sun on the surface + the track's ambient);
			# FM3_PROP_LIT=0: the texture alone, as before
			var done_ := true
			for s_ in mi.mesh.get_surface_count():
				var pm_ := mi.mesh.surface_get_material(s_) as BaseMaterial3D
				if pm_ == null or pm_.albedo_texture == null:
					done_ = false
					continue
				var lm_ := ShaderMaterial.new()
				lm_.shader = RTLIT_SHADER
				lm_.set_shader_parameter("albedo_tex", pm_.albedo_texture)
				if pm_.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
					lm_.set_shader_parameter("alpha_cut", pm_.alpha_scissor_threshold)
				_apply_track_light(lm_, gltf_path)
				var tl_ = _track_light_cache.get(gltf_path)
				var am_ = tl_.get("LightAmbient", tl_.get("ShadowColor")) if tl_ is Dictionary else null
				if am_ is Array:
					lm_.set_shader_parameter("light_ambient", Vector3(am_[0], am_[1], am_[2]))
				var ex_ = pm_.get_meta("extras") if pm_.has_meta("extras") else null
				if ex_ is Dictionary and ex_.has("fm3_rt"):
					lm_.set_shader_parameter("spec", Vector2(ex_["fm3_rt"][0], ex_["fm3_rt"][1]))
				lm_.set_shader_parameter("sun_dir", _sun_to)
				_water_shader_mats.append(lm_)  # (its sun is set once known, with the sea's)
				mi.set_surface_override_material(s_, lm_)
			if done_:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				continue
		if String(mi.name).begins_with("prop_") and _ev("FM3_PROP_UNLIT") != "0":
			# (2026-12-04) the track's CollObjs props (cones, markers) with their own texture, unlit: the game's brake
			# marker is a white board facing away from the sun (RoadAtlanta's "300", ~200) where ours, lit by Godot's sun
			# without a lightmap, came out ~30. FM3_PROP_UNLIT=0: lit as before
			for s_ in mi.mesh.get_surface_count():
				var pm_ := mi.mesh.surface_get_material(s_) as BaseMaterial3D
				if pm_ != null and pm_.albedo_texture != null:
					var um_ := pm_.duplicate() as BaseMaterial3D
					um_.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
					mi.mesh.surface_set_material(s_, um_)
		if _is_car_mesh(mi):
			mi.layers = 2  # (left out of the live reflection cube)
			car_centres.append(mi.global_transform * mi.get_aabb().get_center() if mi.is_inside_tree() else mi.transform * mi.get_aabb().get_center())
		# The sky dome (unlit) surrounds everything: as a shadow caster it would shade the whole scene.
		for s0 in mi.mesh.get_surface_count():
			var m0 := mi.mesh.surface_get_material(s0) as BaseMaterial3D
			if m0 != null and m0.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if not textured:
			mi.material_override = mat
			continue
		for s in mi.mesh.get_surface_count():
			var m := mi.mesh.surface_get_material(s) as StandardMaterial3D
			if m == null:
				mi.set_surface_override_material(s, mat if lit else grey_unshaded)
				continue
			var fm3_extras = m.get_meta("extras").get("fm3") if m.has_meta("extras") and m.get_meta("extras") is Dictionary else null
			if lit and fm3_extras != null:
				# FM3 multi-texture shader family (tools/fm3_families.py, fm3_blend.gdshader)
				var bm_ := _blend_material(m, fm3_extras, gltf_path)
				_track_nosh_valid = _track_nosh_valid or _cshadow_mark(m)
				_track_variant_apply(bm_, m.cull_mode == BaseMaterial3D.CULL_BACK, not _cshadow_mark(m))
				mi.set_surface_override_material(s, bm_)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.set_meta("fm3_static", true)
				baked += 1
				continue
			m = m.duplicate()
			if m.has_meta("extras") and m.get_meta("extras") is Dictionary and bool(m.get_meta("extras").get("fm3_water", false)):
				# the sea's waves (fm3_track_export.py, 2026-12-01): its normal map scrolled in _process (FM3_SEA_WAVES=0: still)
				if lit and _ev("FM3_SEA_SHADER") != "0" and m.normal_texture != null:
					# (its own shader: the waves as reflection, fm3_water.gdshader; FM3_SEA_BASE / FM3_SEA_REFL "r,g,b",
					# FM3_SEA_WAVE, FM3_SEA_SPEC: tests)
					var sw := ShaderMaterial.new()
					sw.shader = WATER_SHADER
					sw.set_shader_parameter("normal_tex", m.normal_texture)
					sw.set_shader_parameter("sun_dir", _sun_to)
					var wcol_ = m.get_meta("extras").get("fm3_water_col")
					if _import_look is Dictionary and wcol_ is Array:
						# (an import's water in its own texture's mean colour, gamma: FM2's 0x5b dark teal, not FM3's open-sea cyan)
						sw.set_shader_parameter("base_col", Vector3(wcol_[0], wcol_[1], wcol_[2]))
					elif _import_look is Dictionary and not m.albedo_color.is_equal_approx(Color(1, 1, 1, m.albedo_color.a)):
						# (an import's water with its game's own colour, e.g. PGR4 Macau's record colour: the base, not FM3's sea)
						sw.set_shader_parameter("base_col", Vector3(m.albedo_color.r, m.albedo_color.g, m.albedo_color.b))
					var wrefl_ = m.get_meta("extras").get("fm3_water_refl")
					if _import_look is Dictionary and wrefl_ is Array:
						# (an import's own reflection colour: a city river under grey-blue walls, not the open sea's pale cyan;
						# import_env.py --water-refl)
						sw.set_shader_parameter("refl_col", Vector3(wrefl_[0], wrefl_[1], wrefl_[2]))
					for kv in [["FM3_SEA_BASE", "base_col"], ["FM3_SEA_REFL", "refl_col"]]:
						if _ev(kv[0]) != "":
							var cv := _ev(kv[0]).split_floats(",")
							sw.set_shader_parameter(kv[1], Vector3(cv[0], cv[1], cv[2]))
					if _ev("FM3_SEA_DEBUG") != "":
						sw.set_shader_parameter("debug_out", int(_ev("FM3_SEA_DEBUG")))
					for kv in [["FM3_SEA_WAVE", "wave"], ["FM3_SEA_SPEC", "spec_k"], ["FM3_SEA_REFL_K", "refl_k"], ["FM3_SEA_TILE_M", "tile"]]:
						if _ev(kv[0]) != "":
							sw.set_shader_parameter(kv[1], float(_ev(kv[0])))
					_water_shader_mats.append(sw)
					mi.set_surface_override_material(s, sw)
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					continue
				_water_mats.append(m)
				if _ev("FM3_SEA_NORMAL") != "":
					m.normal_scale = float(_ev("FM3_SEA_NORMAL"))
				if _ev("FM3_SEA_ROUGH") != "":
					m.roughness = float(_ev("FM3_SEA_ROUGH"))
			if m.resource_name == "fm3_shadow_blob":
				# a car's soft contact shadow (fir_world.py): lie just above the road it would otherwise z-fight
				mi.position += Vector3(0, 0.03, 0)  # (before entering the tree: local = world, glTF nodes sit at the root)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if lit and m.has_meta("extras") and m.get_meta("extras") is Dictionary and m.get_meta("extras").has("fm3_sky_alpha") \
					and m.albedo_texture != null and _ev("FM3_SKY_SHADER") != "0":
				# the game's sky formula (fm3_sky.gdshader, 2026-12-02): texture x (skyScale + skyGain x alpha), gamma space
				var sk := ShaderMaterial.new()
				sk.shader = SKY_SHADER
				sk.set_shader_parameter("albedo_tex", m.albedo_texture)
				sk.set_shader_parameter("sky_scale", float(m.get_meta("extras")["fm3_sky_scale"]))
				sk.set_shader_parameter("sky_gain", float(m.get_meta("extras")["fm3_sky_alpha"]))
				if _ev("FM3_SKY_K") != "":
					sk.set_shader_parameter("test_k", float(_ev("FM3_SKY_K")))
				mi.set_surface_override_material(s, sk)
				continue
			if _blended(m) and _a2c_mat(m) and _ev("FM3_GRASS_BLEND") != "1":
				# grass cards (the only blended materials marked a2c): coverage, as the game draws them (2026-12-13): cards lying over
				# each other cover the same samples; blended they added up, dark streaks on Silverstone's verges. FM3_GRASS_BLEND=1: blended
				m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
				m.alpha_scissor_threshold = 0.4
				if not m.get_meta("extras").has("fm3_cov"):
					m.get_meta("extras")["fm3_cov"] = 50
			if m.has_meta("extras") and m.get_meta("extras") is Dictionary and m.get_meta("extras").has("fm3_sky_gain"):
				# the sky dome's brightness against CrownJewel's (TrackSettings skyScale / tone white point; fm3_track_export)
				var sg := float(m.get_meta("extras")["fm3_sky_gain"])
				if _ev("FM3_SKY_K") != "":
					sg *= float(_ev("FM3_SKY_K"))  # (a test scale on top)
				m.albedo_color = Color(m.albedo_color.r * sg, m.albedo_color.g * sg, m.albedo_color.b * sg, m.albedo_color.a)
			if m.shading_mode != BaseMaterial3D.SHADING_MODE_UNSHADED:  # (the glTF's unlit materials stay unlit)
				m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL if lit else BaseMaterial3D.SHADING_MODE_UNSHADED
			var one_sided_ := m.cull_mode == BaseMaterial3D.CULL_BACK  # (the exporter's doubleSided false: _track_variant_apply)
			_track_nosh_valid = _track_nosh_valid or _cshadow_mark(m)
			m.cull_mode = BaseMaterial3D.CULL_DISABLED
			var vlit_ :=m.has_meta("extras") and m.get_meta("extras") is Dictionary and bool(m.get_meta("extras").get("fm3_vlit", false))
			if lit and vlit_ and m.albedo_texture != null and _ev("FM3_NO_VLIGHT") == "":
				# *_nolm track shaders (fm3_track_export.py): light baked per vertex (COLOR_0), texture x lerp(dark, light,
				# vertex light) as for a lightmap (fm3_baked.gdshader use_vlight). FM3_NO_VLIGHT=1: Godot's lighting as before.
				var sv := ShaderMaterial.new()
				sv.shader = BAKED_BLEND_SHADER if _blended(m) else BAKED_CUT_SHADER if (m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR and _a2c and _a2c_mat(m)) else BAKED_SHADER
				if _clampv(m):
					sv.set_shader_parameter("clamp_v", true)
				_cov_mark(sv, m)
				sv.set_shader_parameter("albedo_tex", m.albedo_texture)
				sv.set_shader_parameter("albedo_color", m.albedo_color)
				sv.set_shader_parameter("gain", baked_gain)
				sv.set_shader_parameter("use_vlight", true)
				var vmod_ = m.get_meta("extras").get("fm3_vlit_mod")
				if vmod_ != null and _import_look is Dictionary and _import_look.has("LightColor"):
					# (an import's baked vertex light, drawn by its game as texture x k x colour, k = fm3_vlit_mod: scaled by k /
					# LightColor so FM3's formula gives that brightness; Sega GT Online's walls clipped white at 1 / k = 2 x too bright)
					var lc_: Array = _import_look["LightColor"]
					sv.set_shader_parameter("vlight_scale", float(vmod_) * (float(_ev("FM3_VLIT_K")) if _ev("FM3_VLIT_K") != "" else 1.0) / maxf((lc_[0] + lc_[1] + lc_[2]) / 3.0, 0.1))
				_highlight(sv, m.get_meta("extras").get("fm3_spec") if m.has_meta("extras") and m.get_meta("extras") is Dictionary else null)
				_highlight2(sv, m, gltf_path)
				_apply_track_light(sv, gltf_path)
				if m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
					sv.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
					_cutout_tests(sv)
				_track_variant_apply(sv, one_sided_, not _cshadow_mark(m))
				mi.set_surface_override_material(s, sv)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.set_meta("fm3_static", true)
				baked += 1
				continue
			var sg_ = m.get_meta("extras").get("fm3_sign") if m.has_meta("extras") and m.get_meta("extras") is Dictionary else null
			if lit and sg_ is Array and m.albedo_texture != null and _ev("FM3_SIGNS") != "0":
				# the moving signs: scrolled or stepped, glowing (fm3_sign.gdshader, 2026-12-13; FM3_SIGNS=0: still)
				var gs_ := ShaderMaterial.new()
				gs_.shader = SIGN_SHADER
				gs_.set_shader_parameter("albedo_tex", m.albedo_texture)
				if m.ao_texture != null:
					gs_.set_shader_parameter("light_tex", m.ao_texture)
				gs_.set_shader_parameter("scroll", Vector2(sg_[0], sg_[1]))
				gs_.set_shader_parameter("frames", Vector2(sg_[2], sg_[3]))
				gs_.set_shader_parameter("cycle", Vector2(sg_[4], sg_[5]))
				gs_.set_shader_parameter("start", float(sg_[6]))
				gs_.set_shader_parameter("glow", float(sg_[7]))
				_apply_track_light(gs_, gltf_path)
				mi.set_surface_override_material(s, gs_)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				baked += 1
				continue
			if lit and m.ao_enabled and m.ao_texture != null and m.ao_on_uv2 and (not _blended(m) or m.albedo_texture != null):
				# FM3's static world: its baked colour lightmap (slot 7, UV2) carries the light; the sun only adds
				# the shadows of dynamic objects (fm3_baked.gdshader). Its own shadows are in the lightmap: it casts none.
				var sm := ShaderMaterial.new()
				sm.shader = BAKED_BLEND_SHADER if _blended(m) else (BAKED_CUT_SHADER if (m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR and _a2c and _a2c_mat(m)) else BAKED_SHADER)
				if _clampv(m):
					sm.set_shader_parameter("clamp_v", true)
				var fk_ := int(m.get_meta("extras").get("fm3_fade", 0)) if m.has_meta("extras") and m.get_meta("extras") is Dictionary else 0
				if fk_ > 0 and _ev("FM3_TREEFADE_VIEW") != "0":
					sm.set_shader_parameter("fade_kind", fk_)
					sm.set_shader_parameter("paint_chan", float(fk_))  # (the static world's field for it: tint2.w)
					sm.set_shader_parameter("tree_fade", fk_ != 3)
				if m.has_meta("extras") and m.get_meta("extras") is Dictionary and bool(m.get_meta("extras").get("fm3_treefade", false)) 						and _ev("FM3_TREEFADE_VIEW") != "0":
					sm.set_shader_parameter("tree_fade", true)  # (tree_* cards: the game's alpha by the card's angle)
					if _ev("FM3_TREEFADE_MAX") != "":
						sm.set_shader_parameter("tree_fade_max", float(_ev("FM3_TREEFADE_MAX")))
					if _ev("FM3_TREE_CUT") != "":
						sm.set_shader_parameter("tree_cut", float(_ev("FM3_TREE_CUT")))
				_highlight(sm, m.get_meta("extras").get("fm3_spec") if m.has_meta("extras") and m.get_meta("extras") is Dictionary else null)
				_highlight2(sm, m, gltf_path)
				sm.set_shader_parameter("albedo_tex", m.albedo_texture)
				if m.has_meta("extras") and m.get_meta("extras") is Dictionary and bool(m.get_meta("extras").get("fm3_vtint", false)):
					sm.set_shader_parameter("use_vtint", true)
				_cov_mark(sm, m)
				sm.set_shader_parameter("light_tex", m.ao_texture)
				sm.set_shader_parameter("albedo_color", m.albedo_color)
				sm.set_shader_parameter("gain", baked_gain)
				_apply_track_light(sm, gltf_path)
				if m.has_meta("extras") and m.get_meta("extras") is Dictionary and m.get_meta("extras").has("fm3_bias") and _ev("FM3_TEX_BIAS") == "":
					sm.set_shader_parameter("tex_bias", minf(float(m.get_meta("extras")["fm3_bias"]), 0.0))  # (the game's, tools/fm3_bias.py)
					sm.set_meta("fm3_bias", true)
				if m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
					sm.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
					_cutout_tests(sm)
				if _blended(m):
					mi.sorting_offset = -1.0  # (decals over the ground they lie on)
				_track_variant_apply(sm, one_sided_, not _cshadow_mark(m))
				mi.set_surface_override_material(s, sm)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.set_meta("fm3_static", true)
				baked += 1
				if m.albedo_texture == null:
					baked_no_tex += 1
				continue
			if lit and _blended(m) and m.roughness < 0.1 and m.albedo_texture == null:
				# car glass: FM3's dark, reflective windows (fm3_carglass.gdshader), not a clear pane
				var lens_ := String(mi.name).contains("detail_glass") or String(mi.name).contains("red_glass")
				var gm_ := _car_material(_lens_shader() if lens_ else CARGLASS_SHADER, m, gltf_path, "FM3_CARGLASS",
					["env_scale", "fresnel_min", "fresnel_power", "max_opacity"])
				if lens_ and gm_.shader == CARGLASS_SHADER:
					gm_.set_shader_parameter("lens", true)
					gm_.set_shader_parameter("lens_filter", _lens_filter())
					gm_.set_shader_parameter("lens_light", float(_ev("FM3_LENS_LIGHT")) if _ev("FM3_LENS_LIGHT") != "" else LENS_LIGHT)
					gm_.set_shader_parameter("amber_light", float(_ev("FM3_AMBER_LIGHT")) if _ev("FM3_AMBER_LIGHT") != "" else AMBER_LIGHT)
				# this mesh's own glass (the game's Media\Cars\ShaderSettings + the car's overrides: lenses red / amber /
				# clear, windows, mirrors); without an entry the shader's defaults = the window
				var gp_: Dictionary = _carmats.get(String(mi.name), {})
				for k_ in gp_:
					var v_ = gp_[k_]
					if v_ is Array:
						gm_.set_shader_parameter(k_, Vector4(v_[0], v_[1], v_[2], v_[3]) if k_ == "glass_color" else Vector3(v_[0], v_[1], v_[2]))
					else:
						gm_.set_shader_parameter(k_, float(v_))
				if not gp_.is_empty():
					glass_set += 1
				_lens_sync(gm_)
				# (offline: FM3_PLAYER_CAR=<car> marks that car's glass as the player's, fm3_carglass player_glass)
				if _ev("FM3_PLAYER_CAR") != "" and String(mi.name).contains(_ev("FM3_PLAYER_CAR")):
					gm_.set_shader_parameter("player_glass", true)
				mi.set_surface_override_material(s, gm_)
				continue
			if lit and m.roughness >= 0.9:
				m.metallic_specular = 0.04  # matte surfaces: almost no sky reflection (FM3's dark trim stays dark)
			if lit and m.roughness_texture != null and m.albedo_texture != null:
				# car paint (fir_world.py writes a roughness texture only for paint): FM3's paint shader
				# (fm3_carpaint.gdshader: lit colour + Fresnel environment reflection + sun highlight)
				var pm_ := _car_material(CARPAINT_SHADER, m, gltf_path, "FM3_CARPAINT",
					["refl_gain", "refl_f0", "spec_gain", "spec_power", "shadow_strength", "refl_metal"])
				if String(mi.name).begins_with("wheel_"):
					# rims are painted (the game's rim material has a PaintScale, 0.75; the capture gave them the paint
					# shader): its colour at that scale and a far weaker reflection than body paint (light grey spokes
					# where the game's are dark; same cause as the chrome's)
					pm_.set_shader_parameter("albedo_color", Vector4(m.albedo_color.r * 0.75, m.albedo_color.g * 0.75, m.albedo_color.b * 0.75, m.albedo_color.a))
					pm_.set_shader_parameter("refl_gain", RIM_REFLECTION)
					pm_.set_shader_parameter("refl_metal", RIM_REFLECTION)
					pm_.set_shader_parameter("spec_gain", 0.3)
					rim_set += 1
				mi.set_surface_override_material(s, pm_)
				continue
			m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
			if lit and m.metallic >= 0.9 and (String(mi.name).begins_with("carbin_") or String(mi.name).begins_with("wheel_")):
				# car chrome (mirror faces, exhaust tips, trim): it reflects the game's own car cube, far darker than this
				# viewer's surroundings (the windows' env_scale 0.2, fm3_carglass.gdshader): the same scale here
				m.albedo_color = Color(m.albedo_color.r * CHROME_SCALE, m.albedo_color.g * CHROME_SCALE, m.albedo_color.b * CHROME_SCALE, m.albedo_color.a)
			if lit and String(mi.name).begins_with("wheel_") and m.metallic < 0.9:
				# rims: the game lights them by its ambient (SH) light, not the sun, at PaintScale 0.75 (ShaderSettings
				# rim): here the sunlit albedo at RIM_SCALE
				m.albedo_color = Color(m.albedo_color.r * RIM_SCALE, m.albedo_color.g * RIM_SCALE, m.albedo_color.b * RIM_SCALE, m.albedo_color.a)
				# (and their reflection: what made them light grey was Godot's reflection of its bright surroundings, the
				# chrome's problem: a colour scale of 0 changed nothing)
				m.metallic_specular = RIM_SPECULAR
				rim_set += 1
			if mi.mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_COLOR:
				m.vertex_color_use_as_albedo = true  # (the cockpit's baked brightness, fm3_track_export.py)
			if m.resource_name.contains("gauge") and m.albedo_texture != null:
				# cockpit gauges: lit markings (the texture's alpha) on a dark face (fm3_gauge.gdshader)
				var gm := ShaderMaterial.new()
				gm.shader = load("res://viewer/fm3_gauge.gdshader")
				gm.set_shader_parameter("tex", m.albedo_texture)
				gm.set_shader_parameter("gain", GAUGE_GAIN)
				mi.set_surface_override_material(s, gm)
				continue
			if _import_look is Dictionary and m.shading_mode == BaseMaterial3D.SHADING_MODE_PER_PIXEL \
					and not _blended(m) and not _is_car_mesh(mi) and not String(mi.name).begins_with("skydome_"):
				# an import's opaque surface: FM3's lightmap formula (fm3_import.gdshader, see _import_look above)
				var im_ := ShaderMaterial.new()
				var icut_ := m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
				im_.shader = IMPORT_CUT_SHADER if icut_ else IMPORT_SHADER
				if icut_:
					im_.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
					_cutout_tests(im_)
				im_.set_shader_parameter("albedo_tex", m.albedo_texture)
				im_.set_shader_parameter("albedo_color", _vec4(m.albedo_color))
				var ex2_ = m.get_meta("extras") if m.has_meta("extras") and m.get_meta("extras") is Dictionary else {}
				im_.set_shader_parameter("use_ao", bool(ex2_.get("fm3_ao", false)) and _ev("FM3_IMPORT_AO") != "0")
				if _ev("FM3_IMPORT_AO_K") != "":
					im_.set_shader_parameter("ao_k", float(_ev("FM3_IMPORT_AO_K")))  # (tests: the bake's strength)
				if icut_ and bool(ex2_.get("fm3_foliage", false)) and _ev("FM3_IMPORT_FOLIAGE") != "0":
					im_.set_shader_parameter("foliage", true)  # (FM3's tree-card light and fade; FM3_IMPORT_FOLIAGE=0: off)
					if _ev("FM3_IMPORT_FOLIAGE_OWN") != "":
						im_.set_shader_parameter("foliage_own", float(_ev("FM3_IMPORT_FOLIAGE_OWN")))
					if _ev("FM3_IMPORT_FADE_MIN") != "":
						im_.set_shader_parameter("foliage_fade_min", float(_ev("FM3_IMPORT_FADE_MIN")))
				im_.set_shader_parameter("use_vcol", m.vertex_color_use_as_albedo and not bool(ex2_.get("fm3_ao", false)))
				_apply_track_light(im_, gltf_path)
				var la_ = _import_look.get("LightAmbient", _import_look.get("ShadowColor", [0.3, 0.3, 0.3]))
				var sk_ := float(_ev("FM3_IMPORT_SKY")) if _ev("FM3_IMPORT_SKY") != "" else 1.0  # (tests: x the sky's share)
				im_.set_shader_parameter("sky", Vector3(la_[0], la_[1], la_[2]) * sk_)
				# (the import's textures are authored for its own game's light (sunlit ground ~ texture x 1), FM3's for ~2 x:
				# ImportAlbedoGain (import_env.py) brings its sunlit ground to its game's brightness; FM3's exposure does the rest.
				# FM3_IMPORT_GAIN=<g> overrides, for tests)
				var ig_ := float(_ev("FM3_IMPORT_GAIN")) if _ev("FM3_IMPORT_GAIN") != "" else float(_import_look.get("ImportAlbedoGain", 1.0))
				im_.set_shader_parameter("gain", ig_)
				mi.set_surface_override_material(s, im_)
				mi.set_meta("fm3_dyn", true)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
				dynlit_set += 1
				continue
			if lit and DYNLIT and m.albedo_texture != null and m.shading_mode == BaseMaterial3D.SHADING_MODE_PER_PIXEL and not _blended(m) \
					and not _is_car_mesh(mi) and not String(mi.name).begins_with("draw") and not String(mi.name).begins_with("skydome_") \
					and m.resource_name != "fm3_shadow_blob":
				# the track's sun-lit surfaces without a lightmap: the game's formula (fm3_dynlit.gdshader)
				var dm := ShaderMaterial.new()
				var cut_ := m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR and _ev("FM3_DYN_CUT") != "0"
				dm.shader = load("res://viewer/fm3_dynlit_cut.gdshader" if cut_ else "res://viewer/fm3_dynlit.gdshader")
				if cut_:
					_cutout_tests(dm)
				dm.set_shader_parameter("albedo_tex", m.albedo_texture)
				dm.set_shader_parameter("albedo_color", _vec4(m.albedo_color))
				dm.set_shader_parameter("use_vcol", m.vertex_color_use_as_albedo)
				if m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
					dm.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
				mi.set_surface_override_material(s, dm)
				mi.set_meta("fm3_dyn", true)
				dynlit_set += 1
				continue
			mi.set_surface_override_material(s, m)
	if lit and DYNLIT_SHADOWS:
		# Static shadows for the sun-lit surfaces (fm3_dynlit): the lightmapped track casts for a second sun that lights only
		# them (DYNLIT_LAYER, set below with the main sun); the main sun ignores static casters (their shadows are in the
		# lightmaps). Meshes mixing both kinds stay with the main sun.
		for mi2 in scene.find_children("*", "MeshInstance3D", true, false):
			if mi2.has_meta("fm3_static"):
				mi2.layers = STATIC_LAYER
				mi2.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			elif mi2.has_meta("fm3_dyn"):
				mi2.layers = DYNLIT_LAYER
	_anim = null
	if lit and textured and not id_mode and _ev("FM3_ANIM") != "0":
		# (the flags, flagpoles and Ferris wheels, moved by the game's own vertex shaders: fm3_anim.gd)
		_anim = ANIM_SCRIPT.new(self)
		var n_anim_: int = _anim.build(gltf_path, scene)
		_water_shader_mats.append_array(_anim.mats)  # (their sun is set once known)
		print("world_view: animated: %d instances in %d draws" % [n_anim_, _anim.nodes.size()])
	_layouts_init(gltf_path)
	_pvs_init(gltf_path, scene)
	if id_mode:
		var fa := FileAccess.open(_out + ".ids.txt", FileAccess.WRITE)
		fa.store_string("
".join(id_lines))
		fa.close()
	if _ev("FM3_HIDE_PARTS") != "":
		# (tests: also on a plain scene load, e.g. a car library model rendered alone)
		for mh in scene.find_children("*", "MeshInstance3D", true, false):
			for h in _ev("FM3_HIDE_PARTS").split(",", false):
				if String(mh.name).contains(h):
					(mh as MeshInstance3D).visible = false
	_visibility_ranges(scene)
	_cube_skip_small(scene)
	var cams := scene.find_children("*", "Camera3D", true, false)
	if cams.is_empty() and ((look_from != "" and look_at != "") or _live_port > 0):
		# (a glTF without a camera, e.g. a car library model: one is made for --look-from / --look-at; and live, where the game's
		# camera drives it: an imported scene, FM2-IMPORT.md, has none of its own)
		var nc := Camera3D.new()
		nc.fov = 50.0
		scene.add_child(nc)
		cams = [nc]
	if cams.is_empty():
		push_error("no camera in the glTF")
		quit(1)
		return
	var cam := cams[0] as Camera3D
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.far = maxf(cam.far, 100000.0)  # the sky dome is ~5 km out (FM3: infinite far plane)
	if look_from != "" and look_at != "":
		var f := look_from.split_floats(",")
		var t := look_at.split_floats(",")
		var xf := Transform3D(Basis(), Vector3(f[0], f[1], f[2])).looking_at(Vector3(t[0], t[1], t[2]), Vector3.UP)
		if cam.is_inside_tree():
			cam.global_transform = xf
		else:
			cam.transform = xf
	if _ev("FM3_FOV") != "":
		cam.fov = float(_ev("FM3_FOV"))  # (tests: a game camera's vertical field of view, degrees)
	cam.current = true
	_cam = cam
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.45, 0.6, 0.8)
	if _ev("FM3_BG_COLOR") != "":
		# (tests: a loud background shows holes in a model, e.g. FM3_BG_COLOR=1,0,1)
		var bc := _ev("FM3_BG_COLOR").split_floats(",")
		env.environment.background_color = Color(bc[0], bc[1], bc[2])
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.5, 0.5, 0.5)
	if lit:
		# A procedural sky for ambient light and reflections (the visible sky is FM3's own dome mesh).
		var sky := Sky.new()
		var psky := ProceduralSkyMaterial.new()
		psky.sky_top_color = Color(0.42, 0.58, 0.8)  # (FM3's sky/fog constant c242: 0.51, 0.69, 0.84)
		psky.sky_horizon_color = Color(0.8, 0.85, 0.9)
		psky.ground_bottom_color = Color(0.25, 0.24, 0.22)
		psky.ground_horizon_color = Color(0.6, 0.62, 0.64)
		sky.sky_material = psky
		env.environment.sky = sky
		# (2026-12-06) The sky is only for the reflections and ambient (REFLECTION_SOURCE_SKY works with any background);
		# drawn as the background it cost 0.18 ms of GPU a triple frame behind FM3's dome, which covers the sky.
		# FM3_BG_SKY=1: drawn as before.
		env.environment.background_mode = Environment.BG_SKY if _ev("FM3_BG_SKY") == "1" else Environment.BG_COLOR
		# (what the sky showed through the holes where a layout's pieces are hidden, seen from above: its ground colour)
		if _ev("FM3_BG_COLOR") == "":
			env.environment.background_color = psky.ground_bottom_color
			if _import_look is Dictionary and _import_look.get("Fog") is Dictionary and not (_import_look["Fog"].get("settings", []) as Array).is_empty():
				# (an import ends where its game's world ended: below the horizon and through the holes no one saw in
				# its game (roofs, courtyards) the donor track's haze colour (its fog's darkest setting), not dark ground)
				var fc_ := Color(1, 1, 1)
				for fs_ in _import_look["Fog"]["settings"]:
					var c_: Array = fs_["color"]
					if c_[0] + c_[1] + c_[2] < fc_.r + fc_.g + fc_.b:
						fc_ = Color(c_[0], c_[1], c_[2])
				env.environment.background_color = fc_
		env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		env.environment.ambient_light_color = Color(0.72, 0.73, 0.75)
		env.environment.ambient_light_energy = 0.85 if filmic else 0.12
		env.environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
		if filmic:
			env.environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
			env.environment.tonemap_exposure = 1.2
			env.environment.adjustment_enabled = true
			env.environment.adjustment_contrast = 1.12
			env.environment.adjustment_saturation = 0.95
		else:
			# FM3's look: the baked world shader already produces the game's (LDR, gamma-space) colour; a linear tone
			# mapper passes it to the screen unchanged.
			env.environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
			env.environment.tonemap_exposure = 1.0
	if lit and _hdr and _ev("FM3_BLOOM") == "1":
		# (2026-12-03, tests) the game's bloom approximated by Godot's glow on the HDR picture: FM3's bright pass keeps the
		# exposed scene above bloomCutoff (TrackSettings; Motegi 1.46), x bloomScale (1.64), blurred down to 32 x 32 and
		# added before the final exposure (LIVE.md "auto-exposure and tone curve"). FM3_BLOOM_CUT / FM3_BLOOM_K /
		# FM3_BLOOM_BLOOM (Godot's glow_bloom) tune it.
		var e_ := env.environment
		e_.glow_enabled = true
		e_.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
		e_.glow_hdr_threshold = float(_ev("FM3_BLOOM_CUT")) if _ev("FM3_BLOOM_CUT") != "" else 1.46
		e_.glow_hdr_scale = 1.0
		e_.glow_intensity = float(_ev("FM3_BLOOM_K")) if _ev("FM3_BLOOM_K") != "" else 1.0
		e_.glow_bloom = float(_ev("FM3_BLOOM_BLOOM")) if _ev("FM3_BLOOM_BLOOM") != "" else 0.0
		for lv_ in 7:
			e_.set_glow_level(lv_, 1.0 if lv_ >= 2 else 0.0)  # (the game blurs a 320 x 192 copy down to 32 x 32: the wide levels)
		e_.glow_normalized = true
	root.add_child(env)
	_world_env = env
	_base_exposure = env.environment.tonemap_exposure
	if lit:
		# Reflections of the real scene (FM3 renders a dynamic environment map for its car paint and glass): one probe
		# around the grid, rendered once from just above the cars.
		var probe := ReflectionProbe.new()
		probe.size = Vector3(260, 80, 260)
		probe.update_mode = ReflectionProbe.UPDATE_ONCE
		probe.max_distance = 1500.0
		probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
		# (above the cars: placed among them, the probe saw the nearest car's interior and every car reflected it)
		var cam_o := cam.global_transform.origin if cam.is_inside_tree() else cam.transform.origin
		var cam_f := -(cam.global_transform.basis.z if cam.is_inside_tree() else cam.transform.basis.z)
		probe.position = cam_o + Vector3(cam_f.x, 0, cam_f.z).normalized() * 15.0 + Vector3(0, 6.0, 0)
		root.add_child(probe)
	var sun := DirectionalLight3D.new()
	sun.light_cull_mask = 0xFFFFF & ~COCKPIT_LAYER & ~DYNLIT_LAYER
	if COCKPIT_PRT:
		sun.light_cull_mask |= COCKPIT_LAYER  # (the cockpit's sun term through the shadow map, fm3_cockpit_prt.gdshader)
	sun.shadow_caster_mask = 0xFFFFF & ~STATIC_LAYER
	if not DYNLIT_SHADOWS:
		sun.light_cull_mask = 0xFFFFF & (~COCKPIT_LAYER if not COCKPIT_PRT else 0xFFFFF)
	sun.rotation_degrees = Vector3(-sun_elev, sun_azim, 0)
	var glights := scene.find_children("*", "DirectionalLight3D", true, false)
	if not glights.is_empty():  # the capture's sun (fir_world.py writes FM3's sun direction)
		sun.global_transform = (glights[0] as Node3D).global_transform if (glights[0] as Node3D).is_inside_tree() else (glights[0] as Node3D).transform
		(glights[0] as Node3D).visible = false
		print("world_view: sun from the glTF")
	sun.light_energy = (1.45 if filmic else 1.3) if lit else 1.0  # (linear tone mapping: calibrated on the grid's cars)
	sun.light_color = Color(1.0, 0.97, 0.92)
	sun.shadow_enabled = (lit or grey_shadow) and not no_shadows and _ev("FM3_NO_SHADOWS") == ""  # (FM3_NO_SHADOWS=1: tests)
	# Edges: FM3 renders with MSAA (its 720p 2x, the recomp up to 4x); live, the main view does too (--msaa N, default 4,
	# --msaa 1 = off)
	if _live_port > 0:
		DisplayServer.window_set_title("Forza Motorsport 3")  # (2026-12-05, one window: the game's own is hidden)
	if _live_port > 0 and _triple_layout == "":
		root.msaa_3d = {1: Viewport.MSAA_DISABLED, 2: Viewport.MSAA_2X, 4: Viewport.MSAA_4X, 8: Viewport.MSAA_8X}.get(int(_ev("FM3_VIEW_MSAA")) if _ev("FM3_VIEW_MSAA") != "" else (_msaa if _msaa > 0 else 4), Viewport.MSAA_4X)
	print("world_view: sun forward ", -sun.global_transform.basis.z if sun.is_inside_tree() else -sun.transform.basis.z, " shadows ", sun.shadow_enabled)
	var sun_fwd := -sun.global_transform.basis.z if sun.is_inside_tree() else -sun.transform.basis.z
	for cm in _car_mats:
		(cm as ShaderMaterial).set_shader_parameter("sun_dir", -sun_fwd)  # (towards the sun: the glass highlight)
	_sun_to = -sun_fwd
	for wm in _water_shader_mats:
		(wm as ShaderMaterial).set_shader_parameter("sun_dir", _sun_to)
	for bm in _blend_mats:
		(bm as ShaderMaterial).set_shader_parameter("sun_dir", _sun_to)
	for fm in _flare_mats:
		(fm as ShaderMaterial).set_shader_parameter("sun_dir", _sun_to)
	print("world_view: %d wheel rim surfaces dimmed, %d sky dome meshes (kept on the camera)" % [rim_set, _sky_nodes.size()])
	if glass_set:
		print("world_view: %d car glass surfaces with the game's own glass settings" % glass_set)
	sun.directional_shadow_max_distance = float(_ev("FM3_SHADOW_DIST")) if _ev("FM3_SHADOW_DIST") != "" else 250.0
	# (tests, optimizing: FM3_SUN_SPLITS=1|2|4 cascades for both suns; each cascade draws its casters again)
	var splits_ := int(_ev("FM3_SUN_SPLITS")) if _ev("FM3_SUN_SPLITS") != "" else 4
	sun.directional_shadow_mode = {1: DirectionalLight3D.SHADOW_ORTHOGONAL, 2: DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS}.get(splits_, DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS)
	if _ev("FM3_SHADOW_HQ") == "1":
		# (FM3_SHADOW_HQ=1, opt-in: sharper sun shadows than Godot's defaults (a 4096 atlas for the four cascades over 250 m,
		# the "soft low" filter): an 8192 atlas, the "soft high" filter and blended cascades; not measured for cost)
		RenderingServer.directional_shadow_atlas_set_size(8192, true)
		RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_HIGH)
		sun.directional_shadow_blend_splits = true
	root.add_child(sun)
	_shadow_sun = sun
	if sun.shadow_enabled and _ev("FM3_SUN_LAYERS") != "0":
		# (2026-11-30, RENDERER-OPTIMIZATION.md 2: the side views (the live cube's faces, the mirror, the exposure view)
		# drew the sun's four shadow cascades each time. The shadowed sun now sits on SUN_MAIN_LAYER, seen by the main
		# views only; a shadowless copy on SUN_AUX_LAYER lights the side views (the baked world needs a directional light
		# to be lit at all). _sun_layers sets the cameras' masks. FM3_SUN_LAYERS=0: as before.)
		sun.layers = SUN_MAIN_LAYER
		var aux := sun.duplicate() as DirectionalLight3D
		aux.layers = SUN_AUX_LAYER
		aux.shadow_enabled = false
		aux.light_cull_mask = sun.light_cull_mask | DYNLIT_LAYER
		root.add_child(aux)
		_sun_layers_on = true
		_sun_layers()
	if CABIN_SUN and COCKPIT_PRT and sun.shadow_enabled:
		# (2026-12-04 night) the cabin's own sun: lights the cockpits only, its shadow cast by the cars and cockpits only.
		# The game's cabin shader takes min(its shadow map, max(the track lightmap's gate, MinShadowValue 0.25)), its
		# shadow map holding the car (the roof shades most of the interior) but not the track's buildings (their shade is
		# the gate's); ours had no shadow at all in the cabin since Godot's held the buildings (Sebring's sunlit leather 70
		# vs the game's 41). FM3_CABIN_SUN=0: the main sun lights the cabin, without its shadow
		var cs := DirectionalLight3D.new()
		cs.transform = sun.transform
		cs.light_color = sun.light_color
		cs.light_energy = sun.light_energy
		# (its shadow cast by the player's exterior body only, as the game's 256 x 256 car shadow pass draws the cars'
		# bodies and no cockpit meshes (the in-car capture's depth-only draws, 2026-12-04): Godot takes a light's casters
		# from the layers it lights, so the body (shadow-only in-car) sits on PLAYER_SHADOW_LAYER then)
		cs.light_cull_mask = COCKPIT_LAYER | PLAYER_SHADOW_LAYER
		cs.shadow_caster_mask = PLAYER_SHADOW_LAYER
		cs.shadow_enabled = true
		cs.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
		cs.directional_shadow_max_distance = 30.0
		if _ev("FM3_CABIN_SUN_BIAS") != "":  # (tests: "bias/normal_bias")
			var b_ := _ev("FM3_CABIN_SUN_BIAS").split_floats("/")
			cs.shadow_bias = b_[0]
			if b_.size() > 1:
				cs.shadow_normal_bias = b_[1]
		if _ev("FM3_CABIN_SUN_SHADOW") == "0":  # (tests: the cabin sun without its shadow)
			cs.shadow_enabled = false
		if _ev("FM3_CABIN_SUN_SPLITS") == "2":  # (tests: two cascades instead of one orthogonal map)
			cs.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
		if _ev("FM3_CABIN_SUN_CASTERS") != "":  # (tests: the caster mask, e.g. 2 = the cars' bodies)
			cs.shadow_caster_mask = int(_ev("FM3_CABIN_SUN_CASTERS"))
		cs.layers = sun.layers
		root.add_child(cs)
		if _sun_layers_on:
			# (its shadowless copy for the side views: the exposure meter's view lights the cabin too, else it metered a
			# dark cabin and raised the whole picture's exposure: Sebring in-car 14.5 -> 18.1 with the cabin sun's
			# shadow off)
			var cs_aux := cs.duplicate() as DirectionalLight3D
			cs_aux.layers = SUN_AUX_LAYER
			cs_aux.shadow_enabled = false
			root.add_child(cs_aux)
		sun.light_cull_mask &= ~COCKPIT_LAYER
		for l_ in root.find_children("*", "DirectionalLight3D", true, false):
			if (l_ as DirectionalLight3D).light_cull_mask != COCKPIT_LAYER | PLAYER_SHADOW_LAYER:
				(l_ as DirectionalLight3D).light_cull_mask &= ~COCKPIT_LAYER
		print("world_view: the cabin's own sun (shadows from the cars only)")
	if lit:
		_setup_exposure(gltf_path)
		_setup_fog(gltf_path)
	if lit and DYNLIT_SHADOWS and dynlit_set > 0:
		# the sun of the track's sun-lit surfaces (fm3_dynlit), its shadows cast by everything incl. the static track
		var sun2 := sun.duplicate() as DirectionalLight3D
		sun2.light_cull_mask = DYNLIT_LAYER
		sun2.shadow_caster_mask = 0xFFFFF & ~COCKPIT_LAYER
		root.add_child(sun2)
		print("world_view: %d sun-lit track surfaces (fm3_dynlit) with static shadows" % dynlit_set)
	print("world_view: camera ", cam.global_transform if cam.is_inside_tree() else cam.transform, " parent ", cam.get_parent().name)
	_track_variants_commit()
	_lod_apply()
	_track_order_apply()
	print("world_view: %d surfaces lit by FM3's baked lightmaps (%d without an albedo texture)" % [baked, baked_no_tex])
	print("world_view: %d mesh instances, camera fov %.2f near %.3f" % [meshes, cam.fov, cam.near])
	if args.has("--library-swap"):
		_library_swap_test(args[args.find("--library-swap") + 1])
	if lit and _live_cube_size > 0 and _ev("FM3_LIVE_CUBE") != "0" and (not _car_mats.is_empty() or _live_port > 0):
		# at the player car: the car meshes' centre nearest the camera, 0.8 m up (live: it follows that car)
		# (2026-11-25: also live without cars in the scene, the capture-free tracks whose cars all come from the
		# library: there the player had reflected the static cube, its roof Motegi 35 against the game's 100)
		var co: Vector3 = cam.global_transform.origin if cam.is_inside_tree() else cam.transform.origin
		var best := co
		var best_d := INF
		for c in car_centres:
			var d := (c as Vector3).distance_to(co)
			if d < best_d:
				best_d = d
				best = c
		_make_live_cube(best + Vector3(0, 0.8, 0))
	if _live_port > 0:
		_udp = PacketPeerUDP.new()
		var err := _udp.bind(_live_port, "127.0.0.1", 8 * 1024 * 1024)  # (8 MB: with the default 64 KB a busy viewer dropped packets, among them a car's once-a-second FM3N name: Silverstone drew one opponent less)
		print("world_view: live camera on udp 127.0.0.1:%d (%s; start FM3 with FM3_LIVE=%d)" % [_live_port, "listening" if err == OK else "bind failed: %d" % err, _live_port])


func _blended(m: BaseMaterial3D) -> bool:
	# (Godot's glTF import gives alphaMode BLEND as alpha with a depth pre-pass)
	return m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA or m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS


var _env := {}


func _env_cube(gltf_path: String, tex_dir: String) -> Cubemap:
	# envcube_0..5.png (fm3_track_export.py: the layout's staticcarcubemap.xpr, D3D face order = Godot's)
	var key := gltf_path.get_base_dir().path_join(tex_dir)
	if not _env.has(key):
		var imgs: Array[Image] = []
		for k in 6:
			var img := Image.load_from_file(key.path_join("envcube_%d.png" % k))
			if img == null:
				_env[key] = null
				return null
			img.convert(Image.FORMAT_RGBA8)
			img.generate_mipmaps()
			imgs.append(img)
		var c := Cubemap.new()
		c.create_from_images(imgs)
		_env[key] = c
	return _env[key]


static func _static_k() -> float:  # (tests: FM3_AI_STATIC_K=<k> on the static cube's brightness)
	return float(_ev("FM3_AI_STATIC_K")) if _ev("FM3_AI_STATIC_K") != "" else 1.0


func _env_cube_gain(gltf_path: String) -> float:
	var f := gltf_path.get_basename() + "_tex/envcube.json"
	if FileAccess.file_exists(f):
		var t = JSON.parse_string(FileAccess.get_file_as_string(f))
		if t is Dictionary and t.has("gain"):
			return float(t["gain"])
	return 2.0


# A colour for a plain vec4 shader uniform. Godot 4.7 converts a Color given to a vec4 uniform from sRGB to linear even
# without source_color; the shaders here linearise themselves (to_linear), so a Color came out darkened twice: library
# cars' paint (white texture x the database colour) measured 22 where the captured copy (the colour in its texture) has
# 55, 56 once passed as a Vector4 (2026-11-24, --library-swap maz_axelasport_05).
static func _vec4(c: Color) -> Vector4:
	return Vector4(c.r, c.g, c.b, c.a)


# A car paint / glass ShaderMaterial from the glTF's material: its colour (and texture), the layout's static car cube.
# Fitting: <env> = comma-separated values for <names> (e.g. FM3_CARPAINT=0.9,0.06,0.8,60,0.85); FM3_CARPAINT_AMB /
# FM3_CARPAINT_SUN = r,g,b override the paint's ambient and sun light.
# A lens's cloudy pass takes the lens's own GlassColor (set after _car_material).
static func _lens_sync(m: ShaderMaterial) -> void:
	if m.shader == CARLENS_SHADER and m.next_pass is ShaderMaterial:
		(m.next_pass as ShaderMaterial).set_shader_parameter("glass_color", m.get_shader_parameter("glass_color"))


# Lamp lenses (2026-11-25): the game draws them with its glass formula (fm3_carglass.gdshader: GlassColor, Fresnel
# opacity, the cube's reflection), so a lens with GlassColor alpha 0 (the RSX's detail_glass_red) is 15% opaque head-on
# and the lamp's mirror-like reflectors show through it (fm3_reflector.gdshader). FM3_LENS=filter: the older fitted
# chain (fm3_carlens multiply filter + fm3_lenscloud + fm3_lensrefl).
static func _lens_shader() -> Shader:
	return CARLENS_SHADER if _ev("FM3_LENS") == "filter" else CARGLASS_SHADER


# How far a lens tints what is behind it (fm3_carglass.gdshader lens_filter); FM3_LENS_FILTER=<k>. First fitted at 0.8
# on the Sebring RSX's colour (tails G / R 0.55 in the game); with the final chain 0.65 scores better: whole frames
# Sebring 22.7 -> 21.9, CrownJewel 18.7 -> 18.6, RSX rear 19.6 -> 18.5, CR-X rear 17.6 -> 18.1 (0.5: RSX 18.1, CR-X 18.3).
const LAMP_SHADER = preload("res://viewer/fm3_lamp.gdshader")
const LAMP_GAME_SHADER = preload("res://viewer/fm3_lamp_game.gdshader")
const LENS_LIFT := 0.0  # (no effect on the PT Cruiser: its grey rings were the lamp cover, _lamp_cover) fm3_carglass.gdshader lens_lift (m)
const LAMP_SHADE := 0.3  # fm3_lamp_game.gdshader lm_shade (the track lightmap in shade; FM3_LAMP_SHADE)
# the bulbs' reflection scale over <tail_light>'s CubeScale 0.2 (FM3_BULB=<k>): fitted on the Sebring RSX (2026-11-26,
# with the opaque lamp material and lens filter 0.45: tails 33.6 / 30.6 -> 25.2 / 23.2, the domes pink chrome as the game's)
const BULB_REFL := 15.0
# 0.45 since the lamps' reflection is drawn opaque (fm3_lamp.gdshader) and so passes through this filter too (2026-11-26):
# Sebring RSX tails 33.6 / 30.6 -> 25.2 / 23.2 (with BULB_REFL 15), CrownJewel CR-X rear 14.8 -> 13.0, Eclipse 18.7 -> 19.5.
const LENS_FILTER := 0.45
# A textured reflector's reflection gain with the car's own settings (_lamp_settings; 2026-11-26). Fitted on the Sebring
# RSX, whose textured_reflector (as 8 other cars') sets CubeMultiplier 2.2, Fresnel min 2.11 > max 0.86 (so a flat 0.86):
# x1 its tails went 137 / 102 / 101 (game 114 / 64 / 62); x0.3 tails 24.1 / 24.1, the old defaults 25.4 / 23.3. Refitted
# at 0.6 once CubeMultiplier was dropped (no shader of the game reads it): tails 24.2 / 24.0 -> 23.2 / 24.9 / 23.9 (three
# boots). The tails' remaining gap is saturation (ours ~88 / 58 / 53, game 114 / 64 / 62): a stronger lens filter takes
# green out without adding red (0.75: 82 / 32 / 27), lens_light 0.6 fits the RSX (22.7 / 23.5) but overbrightens the
# CrownJewel grid's lamps (14.5 -> 24.7); a self-lit bulb floor (FM3_LAMP_SELF) barely shows through the lens.
const TEXTURED_REFL := 0.6
const LAMP_SELF := 0.0  # fm3_lamp.gdshader self_lit (tail-lamp bulbs)
# Black plastic, rubber, frames (flat near-black library materials): no specular sheen (2026-11-26). Godot's default 0.5
# lit them grey from the sky: on the capture-free CrownJewel grid those pixels 21 / 21 / 21 -> 14 / 13 / 13 (game
# 15 / 15 / 15), |diff| 13.2 -> 9.4; darker albedo as well (FM3_PLASTIC_K 0.4) overshot (10.0).
const PLASTIC_SPEC := 0.0
# How far a reflector's reflection takes its texture's colour (fm3_reflector.gdshader tint_amount): 1 made the RSX's
# tails 67 / 32 / 26 (game 114 / 65 / 63), 0 greyed the CR-X's red reflector panel (G / B +16).
const REFLECTOR_TINT := 0.5
# A lens's own colour as lit (fm3_carglass.gdshader lens_light): fitted on the CrownJewel grid's CR-X (2026-11-25).
const LENS_LIGHT := 0.35
const AMBER_LIGHT := -1.0  # (amber lenses: as LENS_LIGHT unless set)
static func _lens_filter() -> float:
	return float(_ev("FM3_LENS_FILTER")) if _ev("FM3_LENS_FILTER") != "" else LENS_FILTER


# A lamp reflector's mirror reflection (fm3_reflector.gdshader) as the next pass of its lit textured material; the
# game's ShaderSettings <reflector> / <textured_reflector> values. FM3_REFLECTOR=<scale> (0 = off).
# A library lamp part (reflector, textured reflector, tail-lamp bulb) as one opaque material: the lit texture plus the
# cube reflection as emission (fm3_lamp.gdshader), so the red lenses in front tint it as the game's do; null for other
# parts. FM3_LAMP_PASS=1: the older plain material + additive reflection pass (_add_reflector_pass).
const LAMP_NAMES := ["textured_reflector", "reverse_light", "tail_light_2", "tail_light2", "brake_light", "tail_light", "reflector"]


# A library car lamp part's own parameters (2026-11-26): <car>_lamps.json (tools/fm3_car_lamps.py), the car's
# shadersettings.xml against Normal.xml's: {cube: reflection scale over the default's, fresnel_*: the car's, glow: brake /
# reverse colour over the default's red}. Node names are carbin_<car>_<material>_<n>. FM3_LAMP_DEFAULTS=1: none (as
# before, every car on the defaults). {} for other parts.
func _lamp_settings(nm: String, gltf_path := "") -> Dictionary:
	if _ev("FM3_LAMP_DEFAULTS") == "1":
		return {}
	if gltf_path != "":
		var stem_ := gltf_path.get_file().get_basename()
		if not _car_lamps.has(stem_):
			var p_ := gltf_path.get_basename() + "_lamps.json"
			var d_ = JSON.parse_string(FileAccess.get_file_as_string(p_)) if FileAccess.file_exists(p_) else {}
			_car_lamps[stem_] = d_ if d_ is Dictionary else {}
			_car_paths[stem_] = gltf_path
	# (case-blind: the library models are loaded by their lowercase name, their meshes are named in the car folder's
	# case, carbin_MIT_EclipseGTS_03_...: no car's own lamp settings applied on the first PC, 2026-11-30)
	var nml := nm.to_lower()
	for stem in _car_lamps:
		if not nml.begins_with("carbin_" + String(stem).to_lower() + "_"):
			continue
		for mat in LAMP_NAMES:
			if nm.contains("_" + mat + "_"):
				return (_car_lamps[stem] as Dictionary).get(mat, {})
		return {}
	return {}


func _lamp_material(m: BaseMaterial3D, nm: String, gltf_path: String) -> ShaderMaterial:
	if _ev("FM3_LAMP_PASS") == "1" or nm.begins_with("cockpit_") or m.albedo_texture == null:
		return null
	var bulb := nm.contains("_tail_light")
	var game := _game_lamps()
	if not nm.contains("_reflector") and not bulb and not (game and nm.contains("_reverse_light")):
		return null
	var k := 1.0
	if bulb:
		k = float(_ev("FM3_BULB")) if _ev("FM3_BULB") != "" else BULB_REFL
	elif _ev("FM3_REFLECTOR") != "":
		k = float(_ev("FM3_REFLECTOR"))
	elif nm.contains("textured_reflector") and not _lamp_settings(nm, gltf_path).is_empty():
		k = float(_ev("FM3_TEXTURED_REFL")) if _ev("FM3_TEXTURED_REFL") != "" else TEXTURED_REFL
	var sm := ShaderMaterial.new()
	sm.shader = LAMP_SHADER
	sm.set_shader_parameter("albedo_tex", m.albedo_texture)
	sm.set_shader_parameter("albedo_color", _vec4(m.albedo_color))
	sm.set_shader_parameter("use_vcol", m.vertex_color_use_as_albedo)
	var cube := _env_cube(gltf_path, gltf_path.get_file().get_basename() + "_tex")
	sm.set_shader_parameter("has_env", cube != null)
	if cube != null:
		sm.set_shader_parameter("env_cube", cube)
		sm.set_shader_parameter("static_cube_gain", _env_cube_gain(gltf_path) * _static_k())
	sm.set_shader_parameter("cube_scale", 0.2 if bulb else (1.0 if nm.contains("textured_reflector") else 1.5))
	var ls := _lamp_settings(nm, gltf_path)
	if not ls.is_empty():
		sm.set_shader_parameter("cube_scale", float(sm.get_shader_parameter("cube_scale")) * float(ls.get("cube", 1.0)))
		for p_ in ["fresnel_min", "fresnel_max", "fresnel_scale", "fresnel_power"]:
			if ls.has(p_):
				sm.set_shader_parameter(p_, float(ls[p_]))
	sm.set_shader_parameter("refl", k)
	# (the bulbs' own texture is a dark dimpled red: tinted by it, their reflection all but vanished; the game's domes
	# read as pink chrome through the lens)
	var tint := float(_ev("FM3_REFLECTOR_TINT")) if _ev("FM3_REFLECTOR_TINT") != "" else REFLECTOR_TINT
	sm.set_shader_parameter("tint_amount", 0.0 if bulb else tint)
	if m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
		sm.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
	if bulb:
		sm.set_shader_parameter("self_lit", float(_ev("FM3_LAMP_SELF")) if _ev("FM3_LAMP_SELF") != "" else LAMP_SELF)
	if game:
		# the game's formula (fm3_lamp_game.gdshader): the car's own CubeScale / Fresnel / highlight, no fitted gains
		var gs := ShaderMaterial.new()
		gs.shader = LAMP_GAME_SHADER
		for p0_ in ["albedo_tex", "has_env", "env_cube", "static_cube_gain", "alpha_cut"]:
			if sm.get_shader_parameter(p0_) != null:
				gs.set_shader_parameter(p0_, sm.get_shader_parameter(p0_))
		sm = gs
		sm.set_shader_parameter("sun_dir", _sun_to)
		# (the game's lamps read the per-frame cube: the player's from t2, the AI cars' "static" slot t3 holds a dynamic
		# cube as their paint's t7 does; FM3_LIVE_LAMP=0: the static cube)
		if _ev("FM3_LIVE_LAMP") != "0" and _live_cube_texs.size() == 6:  # (CrownJewel lamps 15.53 -> 10.87)
			for k_ in 6:
				sm.set_shader_parameter("live%d" % k_, _live_cube_texs[k_])
			sm.set_shader_parameter("live_hdr", _live_cube_hdr())
			sm.set_shader_parameter("has_live", true)
			if _ev("FM3_AI_LAMP_LIVE") != "1":  # (2026-12-13: the static cube on the other cars, as their paint: _ai_live)
				_car_mats.append(sm)
		if _ev("FM3_HDR_CLAMP") != "":
			sm.set_shader_parameter("hdr_clamp", float(_ev("FM3_HDR_CLAMP")))
		sm.set_shader_parameter("lm_shade", float(_ev("FM3_LAMP_SHADE")) if _ev("FM3_LAMP_SHADE") != "" else LAMP_SHADE)
		sm.set_shader_parameter("lamp_gain", float(_ev("FM3_LAMP_GAIN")) if _ev("FM3_LAMP_GAIN") != "" else 1.0)
		sm.set_shader_parameter("cube_scale", 0.2 if bulb else (1.5 if nm.contains("_reflector") and not nm.contains("textured_reflector") else 1.0))
		for p_ in ["fresnel_min", "fresnel_max", "fresnel_scale", "fresnel_power", "spec_amount", "spec_power", "cube_scale"]:
			if ls.has(p_):
				sm.set_shader_parameter(p_, float(ls[p_]))
		if ls.is_empty():
			sm.set_shader_parameter("spec_amount", 4.0)
	return sm


# The game's lamp and lens formulas (decoded 2026-11-26; fm3_lamp.gdshader game_lamp, fm3_carglass.gdshader game_lens).
# FM3_GAME_LAMP=0: the earlier fitted lamps (reflection gains, lens_light / lens_filter).
# A library car's lamp cover: material <glass> on the body model (not the windows <window>, detail / black glass or the
# cockpit's own glass).
static func _lamp_cover(nm: String) -> bool:
	if not nm.begins_with("carbin_") or nm.contains("detail_glass") or nm.contains("black_glass") or nm.contains("red_glass"):
		return false
	var i := nm.rfind("_glass_")
	return i >= 0 and nm.substr(i + 7).is_valid_int()


# The game's car shadows (fm3_dropshadow.gdshader): a soft quad under each car instead of its sun shadow.
# Opt-in (FM3_DROP_SHADOW=1): without their sun shadows the cars lost their self-shadowing too (RoadAtlanta 21.1 -> 23.9).
static func _drop_shadows() -> bool:
	return _ev("FM3_DROP_SHADOW") == "1"


# The body's drop shadow quad (GlobalCarAttribs.xml DropShadowSettings), in car space: the body's footprint (the union of
# its carbin meshes) x 1.075 (the settings' 1.05-1.10 length / 1.06-1.09 width), on the ground under the wheels
# (their centres at attach less the tyre radius).
func _add_drop_shadow(scene_: Node, car, a_att: Transform3D, w_att: Array, layers := 1) -> void:
	var box := AABB()
	var first := true
	var radius := 0.0
	for mi in scene_.find_children("*", "MeshInstance3D", true, false):
		var nm := String(mi.name)
		var bb := (mi as MeshInstance3D).get_aabb()
		if nm.begins_with("carbin_") and not nm.contains("_glass") and not nm.contains("window"):
			box = bb if first else box.merge(bb)
			first = false
		elif nm.begins_with("wheel_"):
			radius = maxf(radius, maxf(bb.size.y, bb.size.z) * 0.5)
	if first:
		return
	var inv := a_att.affine_inverse()
	var ground := 0.0
	for k in 4:
		ground += (inv * (w_att[k] as Transform3D).origin).y / 4.0
	ground -= radius
	var ks := float(_ev("FM3_DROP_SCALE")) if _ev("FM3_DROP_SCALE") != "" else 1.075
	var pm := PlaneMesh.new()
	pm.size = Vector2(box.size.x * ks, box.size.z * ks)
	var mat := ShaderMaterial.new()
	mat.shader = DROPSHADOW_SHADER
	mat.set_shader_parameter("shadow_color", Vector3(_track_shadow_color.r, _track_shadow_color.g, _track_shadow_color.b))
	if _ev("FM3_DROP_OPACITY") != "":
		mat.set_shader_parameter("opacity", float(_ev("FM3_DROP_OPACITY")))
	pm.material = mat
	var mi := MeshInstance3D.new()
	mi.name = "dropshadow_body"
	mi.layers = layers
	mi.mesh = pm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	scene_.add_child(mi)
	var c := box.get_center()
	var off := a_att * Transform3D(Basis.IDENTITY, Vector3(c.x, ground + 0.03, c.z))
	_register_part(mi, car, off, -1, null)
	mi.global_transform = off


static func _game_lamps() -> bool:
	return _ev("FM3_GAME_LAMP") != "0"


var _car_paths := {}  # library car stem -> its glTF (_lamp_settings)
var _lights_tex := {}  # library car _tex dir -> its lights texture (lights_lod0.png), for the game's lens formula
func _lights_texture(nm: String) -> Texture2D:
	var gltf_path := ""
	for stem in _car_paths:
		if nm.to_lower().begins_with("carbin_" + String(stem).to_lower() + "_"):  # (case-blind, as _lamp_settings)
			gltf_path = _car_paths[stem]
	if gltf_path == "":
		return null
	var dir_ := gltf_path.get_basename() + "_tex/"
	if not _lights_tex.has(dir_):
		var t_: Texture2D = null
		for f_ in ["lights_lod0.png", "lights.png"]:
			if FileAccess.file_exists(dir_ + f_):
				var im_ := Image.load_from_file(dir_ + f_)
				if im_ != null:
					im_.generate_mipmaps()
					t_ = ImageTexture.create_from_image(im_)
					break
		_lights_tex[dir_] = t_
	return _lights_tex[dir_]


func _add_reflector_pass(m: BaseMaterial3D, nm: String, gltf_path: String) -> void:
	# (library nodes are named <car>_<material>_<n>: carbin_acu_rsxtypes_02_reflector_9, ..._tail_light_11; the
	# cockpit's own "reflector" parts are not lamps)
	if nm.begins_with("cockpit_"):
		return
	var bulb := nm.contains("_tail_light")
	# black_glass (the windows' black ceramic border): an opaque black surface with a reflection in the game
	# (<black_glass>: CubeScale 0.53, Fresnel min 0.4, no highlight); drawn plain black it framed the RSX's rear window in
	# a dark band the game does not show. FM3_BLACK_GLASS=<scale> (0 = off).
	var frit := nm.contains("_black_glass")
	if not nm.contains("_reflector") and not bulb and not frit:
		return
	var k := 1.0
	if frit:
		# (off by default since 00:05 on 2026-11-26: on the Sebring RSX the pass brightened the window's top border to
		# 59 / 67 / 78, game 18 / 27 / 39; that region's difference 41.0 at 1, 20.1 at 0.5, 11.3 off, the car 17.7 -> 16.7)
		k = float(_ev("FM3_BLACK_GLASS")) if _ev("FM3_BLACK_GLASS") != "" else 0.0
	elif bulb:
		# the tail-lamp bulbs (<tail_light>: CubeScale 0.2, spec 1.7 at 50): FM3_BULB=<scale>, 0 = off
		k = float(_ev("FM3_BULB")) if _ev("FM3_BULB") != "" else 1.0
	elif _ev("FM3_REFLECTOR") != "":
		k = float(_ev("FM3_REFLECTOR"))
	if k <= 0.0:
		return
	var rp := ShaderMaterial.new()
	rp.shader = load("res://viewer/fm3_reflector.gdshader")
	var cube := _env_cube(gltf_path, gltf_path.get_file().get_basename() + "_tex")
	rp.set_shader_parameter("has_env", cube != null)
	if cube != null:
		rp.set_shader_parameter("env_cube", cube)
		rp.set_shader_parameter("static_cube_gain", _env_cube_gain(gltf_path) * _static_k())
	if nm.contains("textured_reflector"):
		rp.set_shader_parameter("cube_scale", 1.0)
		rp.set_shader_parameter("spec_amount", 10.0)
		rp.set_shader_parameter("spec_power", 50.0)
	elif frit:
		rp.set_shader_parameter("cube_scale", 0.53)
		rp.set_shader_parameter("fresnel_min", 0.4)
		rp.set_shader_parameter("spec_amount", 0.0)
	elif bulb:
		rp.set_shader_parameter("cube_scale", 0.2)
		# (the game's SpecularAmount 1.7 made hard white glints on the bulbs that the game does not show)
		rp.set_shader_parameter("spec_amount", 0.0)
		rp.set_shader_parameter("spec_power", 50.0)
	rp.set_shader_parameter("refl", k)
	if _ev("FM3_REFLECTOR_SPEC") != "":
		rp.set_shader_parameter("spec_gain", float(_ev("FM3_REFLECTOR_SPEC")))
	rp.set_shader_parameter("sun_dir", _sun_to)
	if m.albedo_texture != null:
		rp.set_shader_parameter("albedo_tex", m.albedo_texture)
		rp.set_shader_parameter("has_tex", true)
	# the reflection in the reflector's own colour (its texture): untinted, the CR-X's red VTEC panel between its tail
	# lamps (a "reflector") turned grey-pink on the CrownJewel grid (G / B +16 over the game's); FM3_REFLECTOR_TINT=<amount>, 0 = off
	var tint := float(_ev("FM3_REFLECTOR_TINT")) if _ev("FM3_REFLECTOR_TINT") != "" else REFLECTOR_TINT
	rp.set_shader_parameter("tint_by_tex", tint > 0.0)
	rp.set_shader_parameter("tint_amount", tint)
	m.next_pass = rp


const CJ_SH_DIR := Vector3(0.78, 0.76, 0.73)  # CrownJewel's TrackSettings SHDir / SHTop: what the car paint was fitted under
const CJ_SH_TOP := Vector3(0.33, 0.34, 0.36)
var _car_light_cache := {}


# [sun ratio, sky ratio] of this track's car light against CrownJewel's, or [] (no 'SH' in its _track.json, or off)
func _car_light_ratio(gltf_path: String) -> Array:
	if _ev("FM3_NO_TRACK_CAR_LIGHT") != "":
		return []
	if not _car_light_cache.has(gltf_path):
		var f := gltf_path.get_basename() + "_track.json"
		var t = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else null
		var r := []
		if t is Dictionary and t.has("SH") and t["SH"] is Dictionary:
			var d: Array = t["SH"]["dir"]
			var u: Array = t["SH"]["top"]
			r = [Vector3(d[0], d[1], d[2]) / CJ_SH_DIR, Vector3(u[0], u[1], u[2]) / CJ_SH_TOP]
			print("world_view: car light against CrownJewel's: sun x%s, sky x%s" % [r[0], r[1]])
		_car_light_cache[gltf_path] = r
	return _car_light_cache[gltf_path]


# A library car's plain opaque part lit by the game's car SH light (fm3_carsolid.gdshader), or null: only parts with the
# baked sky pair (UV2), not chrome / metal, glass, lamps or the cabin. FM3_CAR_SH=0: off (Godot's lighting).
const CARSOLID_SHADER := preload("res://viewer/fm3_carsolid.gdshader")


const CHROME_SHADER := preload("res://viewer/fm3_chrome.gdshader")
# The wheels' rims, ShaderSettings Normal.xml: PaintScale, SpecularAmount x SpecularColor (blur_rim 5 x 0.03), SpecularPower, SHTransitionWidth
const RIM_SETS := {"blur_rim": [1.0, 0.15, 1.5, 0.1], "blur_lip": [1.0, 0.12, 128.0, 0.1], "inner_rim": [1.0, 4.0, 128.0, 0.1], "outer_rim": [1.0, 4.0, 128.0, 0.1], "_rim": [0.75, 0.0, 1.5, 0.1]}
var _chrome_sets = null  # <cars>/chrome.json (tools/fm3_car_chrome.py): the cars whose shadersettings.xml change their chrome


# A library car's chrome and rims with the game's own formulas (2026-12-13; fm3_chrome.gdshader, fm3_carsolid.gdshader rim), or
# null. FM3_CHROME=0: Godot's metal and dimmed rims as before; =1: the chrome only.
func _car_chrome_material(m: BaseMaterial3D, nm: String, mesh: Mesh, s: int) -> ShaderMaterial:
	if _ev("FM3_CHROME") == "0" or _blended(m) or nm.begins_with("cockpit_") or nm.contains("_interior_"):
		return null
	var shs := _track_sh(_gltf_path)
	if shs.is_empty():
		return null
	var sm: ShaderMaterial = null
	if (m.metallic >= 0.9 and nm.contains("chrome")) or (nm.begins_with("wheel_") and nm.contains("_chrome_") and not nm.contains("blur")):  # (chrome wheels carry a texture the game's shader does not read)
		sm = ShaderMaterial.new()
		sm.shader = CHROME_SHADER
		var second_ := nm.contains("chrome_2") or nm.contains("chrome_3")
		sm.set_shader_parameter("cube_scale", 0.45 if nm.contains("badge_chrome") or nm.contains("chrome_rim") else (0.6 if nm.contains("chrome_blur") else 1.0))
		sm.set_shader_parameter("sh_lerp", 0.15 if second_ else 1.0)
		if nm.contains("badge_chrome") or nm.contains("chrome_rim") or nm.contains("chrome_blur"):
			sm.set_shader_parameter("min_diffuse", 0.0)
			sm.set_shader_parameter("use_diffuse", 0.0)
		sm.set_shader_parameter("has_ab", bool(mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_TEX_UV2))
		if _chrome_sets == null:
			var cf := ProjectSettings.globalize_path("res://").path_join("../out/cars/chrome.json").simplify_path()
			_chrome_sets = JSON.parse_string(FileAccess.get_file_as_string(cf)) if FileAccess.file_exists(cf) else {}
		for c_ in (_chrome_sets if _chrome_sets is Dictionary else {}):
			if nm.contains(String(c_)):
				var o_ = _chrome_sets[c_].get("chrome_2" if nm.contains("chrome_2") else "chrome_3" if nm.contains("chrome_3") else "chrome", {})
				for k_ in o_:
					sm.set_shader_parameter(k_, float(o_[k_]))
		if _ev("FM3_CHROME_GAIN") != "":
			sm.set_shader_parameter("gain", float(_ev("FM3_CHROME_GAIN")))
		for kv_ in _ev("FM3_CHROME_SET").split("/", false):  # (tests: chrome uniforms, name=value/...)
			sm.set_shader_parameter(kv_.get_slice("=", 0), float(kv_.get_slice("=", 1)))
	elif nm.begins_with("wheel_") and _ev("FM3_CHROME") != "1":
		for r_ in RIM_SETS:
			if nm.contains(r_):
				var v_: Array = RIM_SETS[r_]
				sm = ShaderMaterial.new()
				sm.shader = CARSOLID_SHADER
				sm.set_shader_parameter("albedo_color", _vec4(m.albedo_color))
				if m.albedo_texture != null:
					sm.set_shader_parameter("albedo_tex", m.albedo_texture)
				sm.set_shader_parameter("use_vertex_color", bool(mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_COLOR))
				sm.set_shader_parameter("rim", true)
				if _ev("FM3_RIM_GAIN") != "":  # (tests)
					sm.set_shader_parameter("rim_gain", float(_ev("FM3_RIM_GAIN")))
				sm.set_shader_parameter("paint_scale", v_[0])
				sm.set_shader_parameter("spec_amount", v_[1])
				sm.set_shader_parameter("spec_power", v_[2])
				sm.set_shader_parameter("sh_transition_width", v_[3])
				sm.set_shader_parameter("refl_on", true)
				sm.set_shader_parameter("cube_scale", 1.5)
				if _ev("FM3_RIM_TEST") != "":  # (tests: paint scale, highlight, cube scale multipliers)
					var rt_ := _ev("FM3_RIM_TEST").split_floats(",")
					sm.set_shader_parameter("paint_scale", v_[0] * rt_[0])
					sm.set_shader_parameter("spec_amount", v_[1] * rt_[1])
					sm.set_shader_parameter("cube_scale", 1.5 * rt_[2])
				if m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
					sm.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
				break
	if sm == null:
		return null
	sm.set_shader_parameter("sh_top", shs["top"])
	sm.set_shader_parameter("sh_bottom", shs["bottom"])
	sm.set_shader_parameter("sh_dir", shs["dir"])
	for k_ in _live_cube_texs.size():
		sm.set_shader_parameter("live%d" % k_, _live_cube_texs[k_])
	sm.set_shader_parameter("live_hdr", _live_cube_hdr())
	var cube := _env_cube(_gltf_path, _gltf_path.get_file().get_basename() + "_tex")
	if cube != null:
		sm.set_shader_parameter("env_cube", cube)
		sm.set_shader_parameter("has_env", true)
		sm.set_shader_parameter("static_cube_gain", _env_cube_gain(_gltf_path) * _static_k())
	_car_mats.append(sm)  # (the live cube's faces and has_live follow, as the paint's)
	return sm


func _car_solid_material(m: BaseMaterial3D, nm: String, mesh: Mesh, s: int) -> ShaderMaterial:
	if _ev("FM3_CAR_SH") == "0":
		return null
	if not (mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_TEX_UV2) or m.metallic >= 0.5 or _blended(m):
		return null
	if ((nm.contains("_interior_") or nm.contains("_seat")) and _ev("FM3_INTERIOR_SOLID") != "1") or (nm.begins_with("wheel_") and _ev("FM3_CAR_SH_WHEELS") != "1"):
		return null
	if nm.begins_with("cockpit_"):
		# (the cockpit keeps fm3_cockpit.gdshader (_register_part): it sits on a render layer the sun leaves out, and this
		# shader's light comes with the directional light only: the in-car cabin went black, 2026-11-27)
		return null
	var shs := _track_sh(_gltf_path)
	if shs.is_empty():
		return null
	var sm := ShaderMaterial.new()
	sm.shader = CARSOLID_SHADER
	sm.set_shader_parameter("albedo_color", _vec4(m.albedo_color))
	if m.albedo_texture != null:
		sm.set_shader_parameter("albedo_tex", m.albedo_texture)
	sm.set_shader_parameter("use_vertex_color", m.vertex_color_use_as_albedo)
	sm.set_shader_parameter("sh_top", shs["top"])
	sm.set_shader_parameter("sh_bottom", shs["bottom"])
	sm.set_shader_parameter("sh_dir", shs["dir"])
	if m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
		sm.set_shader_parameter("alpha_cut", m.alpha_scissor_threshold)
	# (badges and emblems: polished, with the game's reflection and highlight (Normal.xml); FM3_BADGE_REFL=0: matte as before)
	var bset = null
	if nm.begins_with("badge") or nm.contains("_badge"):
		bset = [4.0, 128.0, 0.15, 1.0, 1.5]
	elif nm.begins_with("emblem") or nm.contains("_emblem"):
		bset = [1.0, 75.0, 0.15, 1.0, 1.0]
	elif nm.contains("_black_glass") and _ev("FM3_BLACK_GLASS") != "0":
		# (the windows' black border: on again 2026-12-13, the cube read the right way round: Laguna Seca, 10/10/11 without, the game 34/33/32)
		bset = [0.0, 80.0, 0.4, 1.0, 1.5]
		sm.set_shader_parameter("cube_scale", 0.53)
	if bset != null and _ev("FM3_BADGE_REFL") != "0":
		var cube_ := _env_cube(_gltf_path, _gltf_path.get_file().get_basename() + "_tex")
		if cube_ != null:
			sm.set_shader_parameter("env_cube", cube_)
			sm.set_shader_parameter("has_env", true)
			sm.set_shader_parameter("static_cube_gain", _env_cube_gain(_gltf_path) * _static_k())
		sm.set_shader_parameter("spec_amount", bset[0])
		sm.set_shader_parameter("spec_power", bset[1])
		sm.set_shader_parameter("refl_on", true)
		sm.set_shader_parameter("fresnel_min", bset[2])
		sm.set_shader_parameter("fresnel_max", bset[3])
		sm.set_shader_parameter("fresnel_power", bset[4])
		for k_ in _live_cube_texs.size():
			sm.set_shader_parameter("live%d" % k_, _live_cube_texs[k_])
		sm.set_shader_parameter("live_hdr", _live_cube_hdr())
		_car_mats.append(sm)  # (the live cube's faces and has_live follow, as the paint's)
	return sm


# The 3D crowd (2026-11-26; on where the scene has <scene>_crowd.json, FM3_CROWD3D=0 off; CrownJewel grid: the stands 17.3 -> 15.4): the scene's spectators (<scene>_crowd.json, tools/fm3_crowd3d.py) drawn with
# the game's own seated people (out/spectators, tools/fm3_spectators.py: static, in their seated pose; the animations
# are not decoded yet) in place of the 'crowd_people' cards: one MultiMesh per figure and texture. The person's facing
# angle as the cards' (their right = (cos a, 0, -sin a)); FM3_CROWD3D_YAW adds a turn (degrees) for tests.
# The track's shade map under the cars (2026-12-01; tools/fm3_shademap.py, <scene>_shade.json / .bin; FM3_SHADEMAP=0
# off): the game projects the track's own lightmaps onto the cars from above (the paint / cockpit shaders' fetch 10,
# trackLightmapSampler) and takes min(smoothstep(DarkPoint, LightPoint, it), the shadow) on their sun term. Here one
# value per car (the mean over 1.5 x 1.5 m around it, the layer the car is on), set as the instance uniform track_shade
# of its parts (fm3_carpaint / fm3_carsolid / fm3_cockpit_prt).
var _shade_tiles := {}  # Vector2i tile -> its index in _shade_bin
var _shade_bin := PackedByteArray()
var _shade_cell := 1.0
var _shade_tile := 32
var _shade_dl := Vector2(0.3, 0.5)
var _shade_val := {}  # car -> the value set on its parts
var _shade_loaded := false


var _water_mats := []  # the sea's materials (their normal map scrolls)
var _water_shader_mats := []  # the sea's fm3_water.gdshader materials (their sun is set once known)


func _water_step(delta: float) -> void:
	if _water_mats.is_empty() or _ev("FM3_SEA_WAVES") == "0":
		return
	for wm in _water_mats:
		(wm as BaseMaterial3D).uv1_offset += Vector3(0.011, 0.007, 0.0) * delta


func _shade_load(gltf_path: String) -> void:
	_shade_loaded = true
	_shade_tiles.clear()
	_shade_val.clear()
	_shade_px_set = false
	_shade_px_center = Vector3(INF, INF, INF)
	RenderingServer.global_shader_parameter_set("fm3_shade_win", Vector4.ZERO)
	if _ev("FM3_SHADEMAP") == "0" or gltf_path == "":
		return
	var sb := gltf_path.get_basename()
	if _layout >= 0 and _layout != _layout_default and FileAccess.file_exists(sb + "_L%02d_shade.json" % _layout):
		sb += "_L%02d" % _layout  # (the shown layout's own map)
	var jf := sb + "_shade.json"
	var bf := sb + "_shade.bin"
	if not FileAccess.file_exists(jf) or not FileAccess.file_exists(bf):
		print("world_view: no shade map (%s)" % jf)
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string(jf))
	if not (j is Dictionary):
		return
	_shade_cell = float(j["cell"])
	_shade_tile = int(j["tile"])
	_shade_dl = Vector2(float(j.get("dark", 0.3)), float(j.get("light", 0.5)))
	_shade_bin = FileAccess.get_file_as_bytes(bf)
	var i := 0
	for t in j["tiles"]:
		_shade_tiles[Vector2i(int(t[0]), int(t[1]))] = i
		i += 1
	print("world_view: shade map: %d tiles of %d m, remap %.2f..%.2f" % [i, _shade_tile, _shade_dl.x, _shade_dl.y])


func _shade_raw(p: Vector3) -> float:
	# the lightmap brightness (0..1) of the surface the point stands on, or -1 where the map has none
	var cx := int(floor(p.x / _shade_cell))
	var cz := int(floor(p.z / _shade_cell))
	var tk := Vector2i(int(floor(float(cx) / _shade_tile)), int(floor(float(cz) / _shade_tile)))
	if not _shade_tiles.has(tk):
		return -1.0
	var t2 := _shade_tile * _shade_tile
	var off: int = int(_shade_tiles[tk]) * t2 * 6
	var li := (cz - tk.y * _shade_tile) * _shade_tile + (cx - tk.x * _shade_tile)
	var th := _shade_bin.decode_s16(off + 2 * t2 + 2 * li)
	if th == -32768:
		return -1.0
	var lh := _shade_bin.decode_s16(off + 4 * t2 + 2 * li)
	# (the top surface unless the car is well below it: a bridge's deck, a tree's crown above the road)
	if lh != -32768 and p.y < float(th) / 10.0 - 1.5:
		return float(_shade_bin[off + t2 + li]) / 255.0
	return float(_shade_bin[off + li]) / 255.0


# The shade per pixel for every car (2026-12-14): the game draws the track's lightmaps from above into one map round the player and each
# car pixel reads it at its own place, so a light edge runs across a car. Here a 128 m window of the shade map (cells of the layer that
# belongs to the player's height; FM3Live.shade_window), moved along every 8 m, as global shader parameters (fm3_shade_tex / _win / _dl);
# farther cars keep their one value (track_shade). FM3_SHADE_PX=0: one value for every car. (2026-12-01: the player's car alone, opt-in.)
const SHADE_PX_N := 256
var _shade_px_tex: ImageTexture = null
var _shade_px_center := Vector3(INF, INF, INF)
var _shade_px_set := false


func _shade_px_update(moves: Dictionary, player) -> void:
	var nat = _fm3_live()
	if _shade_tiles.is_empty() or _ev("FM3_SHADE_PX") == "0" or not nat or not nat.has_method("shade_window"):
		return
	if not moves.has(player) or not _car_inv.has(player):
		return
	var o: Vector3 = (moves[player] as Transform3D) * ((_car_inv[player] as Transform3D).affine_inverse().origin)
	if absf(o.x - _shade_px_center.x) < 8.0 and absf(o.z - _shade_px_center.z) < 8.0 and absf(o.y - _shade_px_center.y) < 1.5:
		return
	if not _shade_px_set:
		_shade_px_set = true
		var keys := PackedInt32Array()
		keys.resize(_shade_tiles.size() * 2)
		for tk in _shade_tiles:
			keys[int(_shade_tiles[tk]) * 2] = tk.x
			keys[int(_shade_tiles[tk]) * 2 + 1] = tk.y
		nat.call("shade_set", _shade_bin, keys, _shade_tile)
		RenderingServer.global_shader_parameter_set("fm3_shade_dl", _shade_dl)
	_shade_px_center = o
	var cx0 := int(floor(o.x / _shade_cell)) - SHADE_PX_N / 2
	var cz0 := int(floor(o.z / _shade_cell)) - SHADE_PX_N / 2
	var img := Image.create_from_data(SHADE_PX_N, SHADE_PX_N, false, Image.FORMAT_L8, nat.call("shade_window", cx0, cz0, SHADE_PX_N, o.y))
	if _shade_px_tex == null:
		_shade_px_tex = ImageTexture.create_from_image(img)
		RenderingServer.global_shader_parameter_set("fm3_shade_tex", _shade_px_tex)
	else:
		_shade_px_tex.update(img)
	RenderingServer.global_shader_parameter_set("fm3_shade_win", Vector4(cx0 * _shade_cell, cz0 * _shade_cell, 1.0 / (SHADE_PX_N * _shade_cell), 0.0))



var _shade_t := {}  # car -> usec of its last shade sample


func _shade_update(moves: Dictionary, player = -1) -> void:
	if not _shade_loaded:
		_shade_load(_gltf_path)
	if _shade_tiles.is_empty():
		return
	# (2026-12-08: each car's 9 lightmap samples at most every 8 ms (125 times a second, the game's cars move 60): every
	# frame they were ~0.03 ms of the single-screen frame)
	var now_us_ := Time.get_ticks_usec()
	for car in moves:
		if not _car_inv.has(car):
			continue
		if now_us_ - int(_shade_t.get(car, -100000)) < 8000:
			continue
		_shade_t[car] = now_us_
		var o: Vector3 = (moves[car] as Transform3D) * ((_car_inv[car] as Transform3D).affine_inverse().origin)
		var sum := 0.0
		var n := 0
		for dx in [-0.75, 0.0, 0.75]:
			for dz in [-0.75, 0.0, 0.75]:
				var v := _shade_raw(o + Vector3(dx, 0.0, dz))
				if v >= 0.0:
					sum += v
					n += 1
		var g := 1.0 if n == 0 else smoothstep(_shade_dl.x, _shade_dl.y, sum / n)
		if absf(g - float(_shade_val.get(car, -1.0))) < 0.02:
			continue
		if not _shade_val.has(car) or absf(g - float(_shade_val[car])) > 0.1:
			print("world_view: track shade %08X %.2f (lightmap %.2f, %d cells)%s" % [car, g, sum / maxi(n, 1), n, " player" if car == player else ""])
		_shade_val[car] = g
		for part in _car_parts:
			if part[1] == car:
				(part[0] as GeometryInstance3D).set_instance_shader_parameter("track_shade", g)


func _crowd3d() -> void:
	if _ev("FM3_CROWD3D") == "0" or _gltf_path == "":
		return
	var jf := _gltf_path.get_basename() + "_crowd.json"
	if _layout >= 0 and FileAccess.file_exists(_gltf_path.get_basename() + "_L%02d_crowd.json" % _layout):
		jf = _gltf_path.get_basename() + "_L%02d_crowd.json" % _layout  # (the shown layout's people)
	_crowd_json = jf
	_crowd_built = true
	var idx_path := _gltf_path.get_base_dir().get_base_dir() + "/spectators/spectators.json"
	if not FileAccess.file_exists(jf) or not FileAccess.file_exists(idx_path):
		print("world_view: no 3D crowd (%s / %s)" % [jf, idx_path])
		return
	var cj: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(jf))
	var people: Array = cj["people"]
	# (the game draws 3D people within TrackSettings' SpriteDistance of the camera and sprites beyond it: the cards stay
	# for the far crowd, faded out inside the distance, and the 3D people are hidden beyond it, _crowd3d_update)
	# (off by default: our far "sprites" are the track's 7-figure card sheet, not the game's sprite renders of these
	# people (Media/Spectators/sprites.xds): every person in 3D measured better, CrownJewel 14.12 -> 13.92;
	# FM3_CROWD3D_SPRITES=1 switches at SpriteDistance)
	_crowd_sd = float(cj.get("sprite_distance", 0.0)) if _ev("FM3_CROWD3D_SPRITES") == "1" else 0.0
	var figs: Array = JSON.parse_string(FileAccess.get_file_as_string(idx_path))
	var sit := []
	for f in figs:
		if f.has("sit"):
			sit.append(f["sit"])
	# (FM3_CROWD3D_POSE=1, test: the person's second index as the pose: 0 seated, else standing; figure 14 = the 15th
	# model in spectators.xml order, standing only)
	var pose_mode := _ev("FM3_CROWD3D_POSE") == "1"
	var hidden := 0
	var shade := Color(1, 1, 1)  # (the cards' colour factor: the track's TrackSettings Crowds dark colour, fm3_track_export)
	for n in root.find_children("crowd_people*", "MeshInstance3D", true, false):
		var cm := (n as MeshInstance3D).get_active_material(0) as BaseMaterial3D
		if cm != null:
			shade = cm.albedo_color
		if _crowd_sd > 0.0 and cm != null:
			var fm := cm.duplicate() as BaseMaterial3D
			fm.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
			fm.distance_fade_min_distance = _crowd_sd - 4.0
			fm.distance_fade_max_distance = _crowd_sd
			(n as MeshInstance3D).material_override = fm
		else:
			(n as MeshInstance3D).visible = false
		hidden += 1
	# The person's second index is its crowd class (2026-11-27): spectators.xml's crowdclass order Sitting, Standing,
	# Drunk, Photographer, Marshall, PitWorker; CrownJewel Ribbon_04: 1,347 / 1,168 / 0 / 79 / 9 / 24. The classes'
	# models: the figure's own _Sit / _Stand, Photographer_Stand, Marshall_Stand, Pitworker_Stand (spectators.json
	# figures 14 / 16 / 15). Which of a figure's two textures is not in the record: picked per person for variety.
	# FM3_CROWD3D_CLASS=0: as before (all seated, the second index as the texture).
	var by_class := _ev("FM3_CROWD3D_CLASS") != "0"
	var special := {3: 14, 4: 16, 5: 15}
	var groups := {}
	var pi_ := 0
	var crowd_cell := float(_ev("FM3_CROWD_CELL")) if _ev("FM3_CROWD_CELL") != "" else 512.0  # (Motegi offline: 96 m cells 161 fps, 256 m 206, 512 m 225, one 245)
	for p in people:
		pi_ += 1
		var key := "%d_%d" % [int(p[0]) % sit.size(), int(p[1]) % 2]
		if by_class:
			var cl := int(p[1])
			var fig := int(special.get(cl, int(p[0]) % 14))
			key = "%d_%s_%d" % [fig, "sit" if cl == 0 else "stand", (pi_ * 7 + int(p[0])) % 2]
		elif pose_mode:
			key = "%d_%s_%d" % [int(p[0]), "sit" if int(p[1]) == 0 else "stand", groups.size() % 2]
		# (and by cell of the ground: one MultiMesh's bounds spanning the whole track are never culled, so every person
		# was drawn in the view, each shadow cascade and the cube faces: Motegi's 24,299 people, 60-80 M primitives)
		key += "@%d_%d" % [int(floor(float(p[2]) / crowd_cell)), int(floor(float(p[4]) / crowd_cell))]
		if not groups.has(key):
			groups[key] = []
		groups[key].append(p)
	var yaw0 := deg_to_rad(float(_ev("FM3_CROWD3D_YAW"))) if _ev("FM3_CROWD3D_YAW") != "" else 0.0
	# (2026-12-13: the angle is the game's, whose z is ours mirrored: pi - angle. The people faced anywhere; mirrored, 93-100 % of them
	# look at the road on 15 of 21 tracks, 0-77 % before. FM3_CROWD3D_MIRROR=0: as before)
	var mir_ := _ev("FM3_CROWD3D_MIRROR") != "0"
	# the game's baked crowd animations (tools/fm3_crowd_anim.py; FM3_CROWD_ANIM=0 still people)
	var anims := {}
	var anim_classes := {}
	var aj := idx_path.get_base_dir() + "/crowd_anim.json"
	if _ev("FM3_CROWD_ANIM") != "0" and FileAccess.file_exists(aj) and FileAccess.file_exists(idx_path.get_base_dir() + "/crowd_anim.bin"):
		var ad = JSON.parse_string(FileAccess.get_file_as_string(aj))
		if ad is Dictionary:
			_crowd_anim_w = int(ad["width"])
			var bytes := FileAccess.get_file_as_bytes(idx_path.get_base_dir() + "/crowd_anim.bin")
			var img := Image.create_from_data(_crowd_anim_w, int(ad["height"]), false, Image.FORMAT_RGBF, bytes)
			_crowd_anim_tex = ImageTexture.create_from_image(img)
			anims = ad["anims"]
			anim_classes = ad["classes"]
			print("world_view: 3D crowd animated: %d animations (%d x %d texels)" % [anims.size(), _crowd_anim_w, int(ad["height"])])
	var crowd_light := _track_crowds(_gltf_path)
	for key in groups:
		var parts: PackedStringArray = (key as String).get_slice("@", 0).split("_")
		var files: Array = sit[int(parts[0])] if parts.size() == 2 else []
		var tex_i := int(parts[1]) if parts.size() == 2 else int(parts[2])
		if parts.size() == 3:
			var fe: Dictionary = figs[mini(int(parts[0]), figs.size() - 1)]
			files = fe.get(parts[1], fe.get("stand", fe.get("sit", [])))
		if files.is_empty():
			continue
		var gp := idx_path.get_base_dir() + "/" + String(files[mini(tex_i, files.size() - 1)])
		# (level of detail: 2 by default (448 triangles a person; Motegi has 24,299 people), FM3_CROWD3D_LOD=0 / 3)
		var lv := _ev("FM3_CROWD3D_LOD") if _ev("FM3_CROWD3D_LOD") != "" else ("2" if people.size() <= 8000 else "3")
		if lv != "0" and FileAccess.file_exists(gp.get_basename() + "_lod" + lv + ".gltf"):
			gp = gp.get_basename() + "_lod" + lv + ".gltf"
		var doc := GLTFDocument.new()
		var st := GLTFState.new()
		if doc.append_from_file(gp, st) != OK:
			continue
		var sc := doc.generate_scene(st)
		var mis := sc.find_children("*", "MeshInstance3D", true, false)
		if mis.is_empty():
			continue
		var mesh := (mis[0] as MeshInstance3D).mesh
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		var animated := not anims.is_empty()
		mm.use_custom_data = animated
		mm.mesh = mesh
		var g: Array = groups[key]
		mm.instance_count = g.size()
		var xfs := []
		var bones_ := 17
		var sp_ := PackedFloat32Array()  # (the static world's crowd: _static_people)
		for i in g.size():
			var q: Array = g[i]
			var b := Basis(Vector3.UP, (PI - float(q[5]) if mir_ else float(q[5])) + yaw0)
			xfs.append(Transform3D(b, Vector3(q[2], q[3], q[4])))
			mm.set_instance_transform(i, xfs[i])
			sp_.append_array([float(q[2]), float(q[3]), float(q[4]), (PI - float(q[5]) if mir_ else float(q[5])) + yaw0, 0.0, 0.0, 0.0, 0.0])
			if animated:
				# the person's animations: one from its class's idle list and one from its cheer list (spectators.xml;
				# the idle again if the class has none), a start frame of its own in the shader (the game picks too;
				# which one is not in the record)
				var cl: Dictionary = anim_classes.get(CROWD_CLASSES[clampi(int(q[1]), 0, CROWD_CLASSES.size() - 1)], {})
				var lst: Array = cl.get("idle", [])
				var chl: Array = cl.get("cheer", [])
				var h := absi(int(q[2] * 97.0) * 31 + int(q[4] * 89.0) * 17 + i)
				if not lst.is_empty() and anims.has(lst[h % lst.size()]):
					var an: Array = anims[lst[h % lst.size()]]
					var ch: Array = an
					if not chl.is_empty() and anims.has(chl[(h / 7) % chl.size()]):
						ch = anims[chl[(h / 7) % chl.size()]]
					bones_ = int(an[2])
					mm.set_instance_custom_data(i, Color(float(an[0]), float(an[1]), float(ch[0]), float(ch[1])))
					for j_ in 4:
						sp_[i * 8 + 4 + j_] = float([an[0], an[1] + 0.01 * int(an[2]), ch[0], ch[1] + 0.01 * int(ch[2])][j_])  # (people_vert.glsl)
				else:
					mm.set_instance_custom_data(i, Color(0, 0, 0, 0))
		_crowd_sets.append([mm, xfs])
		_crowd_gpu.append([gp.trim_suffix("_lod" + lv + ".gltf").trim_suffix(".gltf"), mesh, sp_, bones_])
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		# (no sun shadows from the people: each caster is drawn again per cascade; and not in the cars' reflection cube.
		# FM3_CROWD_SHADOWS=1 as before)
		if _ev("FM3_CROWD_SHADOWS") != "1":
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.layers = CROWD_LAYER
		if _ev("FM3_CROWD3D_SHADE") == "dark" and mesh.get_surface_count() > 0:
			# (tests: unshaded, the texture x the track's crowd dark colour, as the cards)
			var m0s := mesh.surface_get_material(0) as BaseMaterial3D
			if m0s != null:
				var m1s := m0s.duplicate() as BaseMaterial3D
				m1s.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				m1s.albedo_color = shade
				mmi.material_override = m1s
		elif animated and mesh.get_surface_count() > 0 and mesh.surface_get_material(0) is BaseMaterial3D:
			# (animated: fm3_crowd.gdshader skins each person from the game's baked animations; the same brightness)
			var cs := ShaderMaterial.new()
			cs.shader = CROWD_SHADER
			cs.set_shader_parameter("albedo_tex", (mesh.surface_get_material(0) as BaseMaterial3D).albedo_texture)
			# (lit as the game lights its people: the track's Crowds dark / light by n.l to the sun, fm3_crowd.gdshader;
			# FM3_CROWD3D_K=<k> a factor for tests)
			var kk2 := float(_ev("FM3_CROWD3D_K")) if _ev("FM3_CROWD3D_K") != "" else 1.0
			cs.set_shader_parameter("albedo_color", Vector4(kk2, kk2, kk2, 1.0))
			cs.set_shader_parameter("sun_dir", _sun_to)
			if not crowd_light.is_empty():
				cs.set_shader_parameter("crowd_dark", crowd_light[0])
				cs.set_shader_parameter("crowd_light", crowd_light[1])
			cs.set_shader_parameter("anim_tex", _crowd_anim_tex)
			cs.set_shader_parameter("anim_on", true)
			cs.set_shader_parameter("tex_width", _crowd_anim_w)
			cs.set_shader_parameter("bones", bones_)
			cs.set_shader_parameter("cars_tex", _crowd_cars_tex())
			if _ev("FM3_CROWD_CHEER_M") != "":
				cs.set_shader_parameter("cheer_r", float(_ev("FM3_CROWD_CHEER_M")))
			mmi.material_override = cs
		elif _ev("FM3_CROWD3D_K") != "0" and mesh.get_surface_count() > 0:
			# (the people's brightness under Godot's light: x0.7 fitted (CrownJewel people 38.8 -> 29.5, mean 69 / 63 / 57
			# against the game's 70 / 65 / 61); the game's own crowd shading (TrackSettings Crowds dark / light) is not
			# decoded: its dark colour alone, unshaded (FM3_CROWD3D_SHADE=dark), 31.2. FM3_CROWD3D_K=<k>; 0 = Godot's as is)
			var m0 := mesh.surface_get_material(0) as BaseMaterial3D
			if m0 != null:
				var m1 := m0.duplicate() as BaseMaterial3D
				var kk := float(_ev("FM3_CROWD3D_K")) if _ev("FM3_CROWD3D_K") != "" else 0.7
				m1.albedo_color = Color(kk, kk, kk, 1.0)
				mmi.material_override = m1
		root.add_child(mmi)
		_crowd_nodes.append(mmi)
		sc.free()
	_static_people()
	print("world_view: 3D crowd: %d people in %d groups (%d card meshes hidden)" % [people.size(), groups.size(), hidden])


var _crowd_gpu := []  # a group for _static_people: [the figure's file without its level, the middle mesh, 8 floats a person, bones]
var _crowd_sets := []  # [MultiMesh, [Transform3D per person]]
var _crowd_nodes := []  # (the MultiMeshInstance3Ds: rebuilt on a layout change)
var _crowd_json := ""
var _crowd_built := false
const CROWD_SHADER := preload("res://viewer/fm3_crowd.gdshader")
const CROWD_CLASSES := ["Sitting", "Standing", "Drunk", "Photographer", "Marshall", "PitWorker"]  # (the record's second index)
var _crowd_anim_tex: ImageTexture = null
var _cheer_img: Image = null
var _cheer_tex: ImageTexture = null
var _cheer_ms := 0
var _cheer_log_ms := 0


# The cars' positions for the crowd's cheering (fm3_crowd.gdshader): one 16 x 1 float texture all crowd materials
# share, updated ten times a second from the cars' scenes (FM3_CROWD_CHEER_M=<m> the distance, default 60; 0 = never).
func _crowd_cars_tex() -> ImageTexture:
	if _cheer_tex == null:
		_cheer_img = Image.create_empty(16, 1, false, Image.FORMAT_RGBAF)
		_cheer_img.fill(Color(0, 0, 0, 0))
		_cheer_tex = ImageTexture.create_from_image(_cheer_img)
	return _cheer_tex


func _crowd_cheer_update() -> void:
	var now := Time.get_ticks_msec()
	if _cheer_tex == null or now - _cheer_ms < 100:
		return
	_cheer_ms = now
	_cheer_img.fill(Color(0, 0, 0, 0))
	# (each car's position as _update_live_cars computed it this frame: the library scenes' roots stay put, their parts
	# move; the first version read the roots and cheered only near the world's origin)
	var k := 0
	for c in _drawn_car_pos:
		if k >= 16:
			break
		var p: Vector3 = _drawn_car_pos[c]
		_cheer_img.set_pixel(k, 0, Color(p.x, p.y, p.z, 1.0))
		k += 1
	_cheer_tex.update(_cheer_img)
	if _ev("FM3_CHEER_LOG") == "1" and now - _cheer_log_ms > 5000:
		_cheer_log_ms = now
		var parts_ := []
		for c in _drawn_car_pos:
			var sc_ = _car_scene.get(c)
			parts_.append("%08X drawn %s root %s" % [c, str((_drawn_car_pos[c] as Vector3).round()), str((sc_ as Node3D).global_position.round()) if is_instance_valid(sc_) else "-"])
		print("world_view: cheer positions: ", ", ".join(parts_))
var _crowd_anim_w := 2048
var _crowd_sd := 0.0  # SpriteDistance (m); 0 = every person in 3D


# Every 10 frames: the 3D people beyond SpriteDistance of the camera hidden (scaled to nothing), the near ones shown.
func _crowd3d_update() -> void:
	if _crowd_sets.is_empty() or _crowd_sd <= 0.0 or _frames % 10 != 0:
		return
	var cam := root.get_camera_3d()
	if cam == null:
		return
	var c := cam.global_position
	var sd2 := _crowd_sd * _crowd_sd
	var none := Transform3D(Basis().scaled(Vector3.ZERO), Vector3.ZERO)
	for set_ in _crowd_sets:
		var mm: MultiMesh = set_[0]
		var xfs: Array = set_[1]
		for i in xfs.size():
			var x: Transform3D = xfs[i]
			mm.set_instance_transform(i, x if x.origin.distance_squared_to(c) < sd2 else none)


# *_clampv_* track shaders (fm3_track_export.py extras fm3_clampv): V sampled clamped (2026-12-02)
static func _clampv(m: BaseMaterial3D) -> bool:
	if _ev("FM3_CLAMPV") == "0":
		return false
	return m.has_meta("extras") and m.get_meta("extras") is Dictionary and bool(m.get_meta("extras").get("fm3_clampv", false))


# FM3's cull state and car shadows on the track (2026-12-09; from the CrownJewel grid capture: the cull register and
# whether the main pass binds the car shadow map, t11). The exporter writes doubleSided false for the materials the game
# draws one-sided (fm3_track_export.py '#1s': every track shader but *_2sd and diff_spec_ovly_2) and extras fm3_cshadow
# for the ones that take the cars' shadow ('#cs': road*, rdline*, rdedg*, shldr*, barr*). Their track ShaderMaterials
# get a copy of their shader: cull_back where one-sided, shadows_disabled where the game draws no car shadow (Godot then
# skips the sun's shadow lookups there; terrain, trees, walls, cards). _track_variant_apply registers a material,
# _track_variants_commit (after the scene's materials, when the scene has fm3_cshadow marks at all: older scenes keep
# their shadows) sets the shaders. FM3_TRACK_CULL=0 / FM3_TRACK_NOSH=0: off; same-boot A/B: FM3_TRACKCULL2_TOGGLE=1,
# FM3_CSHADOW2_TOGGLE=1.
var _track_cull_on := _ev("FM3_TRACK_CULL") != "0"
var _track_nosh_on := _ev("FM3_TRACK_NOSH") != "0"
var _track_nosh_valid := false  # (the scene carries fm3_cshadow marks)
var _var_cache := {}  # "base id|cull|nosh" -> Shader
var _var_of := {}  # variant Shader -> [base Shader, cull, nosh]
var _track_vmats := []  # [ShaderMaterial, base Shader, one-sided, no car shadow, blend mode or -1]
# (2026-12-09) The fm3_blend family's recipe as a constant: its shaders branch on a uniform `mode` over ~20 recipes, so
# the GPU runs every surface with the registers of the largest; per mode the compiler keeps only that recipe.
# FM3_BLEND_MODECONST=0 off; FM3_MODECONST_TOGGLE=1 same-boot A/B.
var _track_modeconst_on := _ev("FM3_BLEND_MODECONST") != "0"


func _track_variant(base: Shader, cull: bool, nosh: bool, mode: int = -1) -> Shader:
	if not cull and not nosh and mode < 0:
		return base
	var k_ := "%d|%d|%d|%d" % [base.get_instance_id(), int(cull), int(nosh), mode]
	if not _var_cache.has(k_):
		var c_ := base.code  # (the file's own shader: a copy's code read back can be stale in the running viewer)
		if not c_.contains("render_mode "):
			_var_cache[k_] = base
		else:
			if cull:
				c_ = c_.replace("render_mode cull_disabled", "render_mode cull_back")
			if nosh:
				c_ = c_.replace("render_mode ", "render_mode shadows_disabled, ")
			if mode >= 0:
				c_ = c_.replace("#include \"res://viewer/fm3_blend.gdshaderinc\"", "#define FM3_MODE_CONST %d\n#include \"res://viewer/fm3_blend.gdshaderinc\"" % mode)
			var v_ := Shader.new()
			v_.code = c_
			_var_cache[k_] = v_
			_var_of[v_] = [base, cull, nosh, mode]
	return _var_cache[k_]


# The material's shader without the variant (for the checks that compare shaders).
func _shader_base(sh: Shader) -> Shader:
	return _var_of[sh][0] if _var_of.has(sh) else sh


func _track_variant_apply(sm: ShaderMaterial, one_sided: bool, no_cshadow: bool) -> void:
	var base_ := _shader_base(sm.shader)
	sm.set_meta("fm3_var", [one_sided, no_cshadow])  # (the merge's groups take it over)
	var mode_ := -1
	if base_ == BLEND_SHADER or base_ == BLEND_ALPHA_SHADER:
		var mv_ = sm.get_shader_parameter("mode")
		mode_ = int(mv_) if mv_ != null else 1
	_track_vmats.append([sm, base_, one_sided, no_cshadow, mode_])
	sm.shader = _track_variant(base_, one_sided and _track_cull_on, no_cshadow and _track_nosh_on and _track_nosh_valid,
		mode_ if _track_modeconst_on else -1)


# (offline GPU attribution, 2026-12-09: FM3_HIDE_SHADER=<shader file name> hides the meshes drawn with it, "crowd" the
# 3D crowd's multimeshes; with --bench and --gpu-profile the pass times without that group)
func _hide_shader_test() -> void:
	var want := _ev("FM3_HIDE_SHADER")
	if want == "":
		return
	var n_ := 0
	for c_ in root.find_children("*", "GeometryInstance3D", true, false):
		var hit_ := false
		if c_ is MultiMeshInstance3D:
			hit_ = want == "crowd"
		elif c_ is MeshInstance3D and (c_ as MeshInstance3D).mesh != null:
			var mi_ := c_ as MeshInstance3D
			for s_ in mi_.mesh.get_surface_count():
				var m_ := mi_.get_active_material(s_)
				var k_ := m_.get_class() if m_ != null else "none"
				if m_ is ShaderMaterial and (m_ as ShaderMaterial).shader != null:
					k_ = _shader_base((m_ as ShaderMaterial).shader).resource_path.get_file().get_basename()
				if k_ == want:
					hit_ = true
					break
		if hit_:
			(c_ as GeometryInstance3D).visible = false
			n_ += 1
	print("world_view: hide-shader test: %s, %d instances hidden" % [want, n_])


# FM3's levels of detail (2026-12-09 night; fm3_track_export.py lod_ranges): groups whose material carries extras
# fm3_range [begin, end] (game metres; end -1 = none) are drawn only in that distance band, as visibility ranges (Godot
# measures them per view to the mesh's box centre). The game chose its distances for 720p: scaled by the window's height
# / 720 (FM3_LOD_SCALE=<factor> instead). _lod_mode 0 (FM3_LOD=0, or FM3_LOD_TOGGLE's off periods): as before the
# levels, the near model at every distance (farther levels hidden).
var _lod_nodes: Array = []  # [MeshInstance3D, begin, end]
var _lod_mode := 0 if _ev("FM3_LOD") == "0" else 1


func _lod_scale() -> float:
	if _ev("FM3_LOD_SCALE") != "":
		return float(_ev("FM3_LOD_SCALE"))
	return maxf(float(root.size.y), 720.0) / 720.0


func _lod_apply() -> void:
	if _lod_nodes.is_empty():
		return
	var k := _lod_scale()
	var far_ := 0
	for e_ in _lod_nodes:
		var mi: MeshInstance3D = e_[0]
		if not is_instance_valid(mi):
			continue
		var b: float = e_[1]
		var e: float = e_[2]
		if _lod_mode == 1:
			mi.visibility_range_begin = b * k
			mi.visibility_range_end = e * k if e > 0.0 else 0.0
			mi.set_meta("fm3_lod_off", false)
		else:
			mi.visibility_range_begin = 0.0
			mi.visibility_range_end = 0.0
			mi.set_meta("fm3_lod_off", b > 0.0)  # (the farther levels: hidden, see _lod_visible)
		far_ += int(b > 0.0)
	_lod_visible()
	print("world_view: levels of detail %s: %d groups by distance (%d farther levels), distances x%.2f" % [
		"on" if _lod_mode == 1 else "off (near model everywhere)", _lod_nodes.size(), far_, k])


# (mode 0 hides the farther levels through the layers, so the PVS's and the layouts' visibility stay theirs)
func _lod_visible() -> void:
	for e_ in _lod_nodes:
		var mi: MeshInstance3D = e_[0]
		if not is_instance_valid(mi):
			continue
		if bool(mi.get_meta("fm3_lod_off", false)):
			if not mi.has_meta("fm3_lod_layers"):
				mi.set_meta("fm3_lod_layers", mi.layers)
			mi.layers = 0
		elif mi.has_meta("fm3_lod_layers"):
			mi.layers = int(mi.get_meta("fm3_lod_layers"))
			mi.remove_meta("fm3_lod_layers")


# The static world (2026-12-12, STATIC-WORLD.md; on by default with our Godot build, FM3_STATIC=0 off): the opaque track meshes drawn by FM3Static from
# GPU-culled lists inside Godot's opaque pass, instead of one Godot draw a mesh and view. Their nodes stay (the layouts' and
# the PVS's visibility is read from them) but leave Godot's scenario. FM3_STATIC_TOGGLE=1: a same-boot A/B;
# FM3_STATIC_CHUNK=<triangles a chunk>; FM3_STATIC_DEBUG=1: each material a flat colour.
var _sw = null
var _sw_nodes: Array = []
var _sw_on := false


func _static_build() -> void:
	if _ev("FM3_STATIC") == "0":
		return
	if not ClassDB.class_exists("FM3Static"):
		print("world_view: static world: needs our Godot build (FM3Static)")
		return
	var t0 := Time.get_ticks_msec()
	_sw = ClassDB.instantiate("FM3Static")
	_sw_nodes.clear()
	var left_ := {}
	var refs: Array = []  # (a fm3_blend and a fm3_baked material: what all share is read from them)
	var ref_of := {}
	var take_: Array = []
	var skip_ := _ev("FM3_STATIC_SKIP").split("+", false)  # (tests: meshes whose name contains one of these left out, e.g. Paddock+Pit_lines)
	for n in _scene.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh == null or mi.mesh.get_surface_count() != 1:
			continue
		var skipped_ := false
		for k_ in skip_:
			skipped_ = skipped_ or String(mi.name).contains(k_) or String(mi.get_parent().name).contains(k_)
		if skipped_:
			mi.visible = false
			continue
		var sm := mi.get_active_material(0) as ShaderMaterial
		if sm != null and sm.shader == SKY_SHADER and _ev("FM3_STATIC_SKY") != "0":
			take_.append([4, take_.size(), mi, sm, 100, [false, true], 4, SKY_SHADER])
			continue
		if sm == null or not sm.has_meta("fm3_var"):
			continue
		var base_ := _shader_base(sm.shader)
		var blended_ := base_ == BAKED_BLEND_SHADER or base_ == BLEND_ALPHA_SHADER
		if base_ != BAKED_SHADER and base_ != BLEND_SHADER and (base_ != BAKED_CUT_SHADER or _ev("FM3_STATIC_CUT") == "0") \
				and (not blended_ or _ev("FM3_STATIC_BLEND") == "0"):
			continue
		if mi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			left_["casts a shadow"] = int(left_.get("casts a shadow", 0)) + 1
			continue
		var cut_ := 0
		if base_ != BLEND_SHADER and not blended_ and sm.get_shader_parameter("alpha_cut") != null and float(sm.get_shader_parameter("alpha_cut")) >= 0.0:
			cut_ = 2 if base_ == BAKED_CUT_SHADER else 1
		if blended_:
			cut_ = 3
			if int(sm.get_shader_parameter("mode")) == 29 and _ev("FM3_GLASS_BLEND") != "1":  # (windows cover samples and write depth, as the game's)
				cut_ = 2
				blended_ = false
		var mode_ := 0
		if base_ == BLEND_SHADER or base_ == BLEND_ALPHA_SHADER:
			var mv_ = sm.get_shader_parameter("mode")
			mode_ = int(mv_) if mv_ != null else 1
		var var_: Array = sm.get_meta("fm3_var")
		take_.append([{0: 0, 13: 1, 22: 2}.get(mode_, 3) if blended_ else 0, take_.size(), mi, sm, mode_, var_, cut_, base_])
	take_.sort()  # (the blended ones in their drawing order: grass, the road's edges, then the lines)
	for t_ in take_:
		var mi: MeshInstance3D = t_[2]
		var sm: ShaderMaterial = t_[3]
		var mode_: int = t_[4]
		var var_: Array = t_[5]
		var cut_: int = t_[6]
		var base_: Shader = t_[7]
		var id_: int = _sw.call("add", mi.mesh, mi.global_transform if cut_ != 4 else Transform3D(mi.global_transform.basis, Vector3.ZERO), sm, mode_, not (bool(var_[0]) and _track_cull_on),
			not (bool(var_[1]) and _track_nosh_on and _track_nosh_valid), mi.layers, cut_)
		if id_ < 0:
			continue
		mi.set_meta("fm3_sw", id_)
		_sw_nodes.append(mi)
		if not ref_of.has(base_):
			ref_of[base_] = sm
	if ref_of.has(BLEND_SHADER):
		refs.append(ref_of[BLEND_SHADER])
	if ref_of.has(BAKED_SHADER):
		refs.append(ref_of[BAKED_SHADER])
	if _lod_mode == 1 and not _lod_nodes.is_empty() and _sw.has_method("set_ranges"):
		# (2026-12-15) The game's levels of detail in the static world: each node's band, measured by the GPU's cull per view from its
		# camera to the node's box centre (as Godot's visibility ranges), scaled as _lod_apply's
		var k_ := _lod_scale()
		var rg_ := PackedFloat32Array()
		rg_.resize(_sw_nodes.size() * 5)
		var n_r := 0
		for e_ in _lod_nodes:
			var lmi: MeshInstance3D = e_[0]
			if not is_instance_valid(lmi) or not lmi.has_meta("fm3_sw"):
				continue
			var id2_: int = lmi.get_meta("fm3_sw")
			if id2_ * 5 + 4 >= rg_.size():
				continue
			var cen_: Vector3 = lmi.global_transform * lmi.get_aabb().get_center()
			rg_[id2_ * 5] = cen_.x
			rg_[id2_ * 5 + 1] = cen_.y
			rg_[id2_ * 5 + 2] = cen_.z
			rg_[id2_ * 5 + 3] = float(e_[1]) * k_ if float(e_[1]) > 0.0 else 0.0
			rg_[id2_ * 5 + 4] = float(e_[2]) * k_ if float(e_[2]) > 0.0 else 0.0
			n_r += 1
		_sw.call("set_ranges", rg_)
		print("world_view: static world: %d nodes by distance (levels of detail x%.2f)" % [n_r, k_])
	var err: String = _sw.call("build", "res://static", int(_ev("FM3_STATIC_CHUNK")) if _ev("FM3_STATIC_CHUNK") != "" else 128)
	if err != "":
		push_error("static world: " + err)
		print("world_view: static world FAILED: " + err)
		_sw = null
		_sw_nodes.clear()
		return
	var g := {}
	for k in ["ambient", "sun", "shadow_strength", "shadow_tint", "road_spec", "road_gloss", "sun_dir", "road_spec_on", "env_zenith", "env_horizon",
			"env_ground", "road_gate_clamp", "road_skid_sat", "grain_lum", "alpha_mip_k", "paint_gain", "road1_gain", "unlit_level", "out_max",
			"relief_flip", "tree_cut", "tree_fade_max"]:
		for r_ in refs:
			var v_ = (r_ as ShaderMaterial).get_shader_parameter(k)
			if v_ != null:
				g[k] = v_
				break
	g["sky_dy"] = _sky_dy
	if _ev("FM3_ALPHA_MIP_K") != "":
		g["alpha_mip_k"] = float(_ev("FM3_ALPHA_MIP_K"))
	g["debug_colors"] = _ev("FM3_STATIC_DEBUG") == "1"
	_sw.call("set_globals", g)
	if _ev("FM3_STATIC_OCCL") == "0":
		_sw.call("set_occlusion", false)
	if _ev("FM3_STATIC_PREPASS") == "1":
		_sw.call("set_prepass", true)
	_static_set(true)
	_static_people()
	print("world_view: static world: %s, left to Godot %s, %d ms" % [str(_sw.call("stats")), str(left_), Time.get_ticks_msec() - t0])


func _static_set(on: bool) -> void:
	if _sw == null:
		return
	_sw_on = on
	for mi in _sw_nodes:
		if is_instance_valid(mi):
			RenderingServer.instance_set_scenario((mi as MeshInstance3D).get_instance(), RID() if on else (mi as MeshInstance3D).get_world_3d().scenario)
	_static_hidden()
	_static_people_show()
	_sw.call("set_enabled", on)


# (2026-12-12) The mirrors see to the horizon, as the game's, when the static world draws the track (there distance costs next
# to nothing); with Godot's own drawing 300 m as before, without a sky. FM3_MIRROR_FAR=<metres>.
func _mirror_far() -> float:
	if _ev("FM3_MIRROR_FAR") != "":
		return float(_ev("FM3_MIRROR_FAR"))
	return 100000.0 if _sw_on else MIRROR_FAR


# The 3D crowd in the static world's path (2026-12-12): every person tested, posed and drawn by the GPU in one of three levels
# of detail by their height on screen (the game's files have them; before, everybody used the middle one), instead of
# whole 512 m groups. FM3_STATIC_CROWD=0: Godot's MultiMeshes; FM3_STATIC_CROWD_LOD=<full px>,<middle px>, or "mid": the
# middle level for everybody, as before.
var _sw_people := false


func _static_people() -> void:
	_sw_people = false
	if _sw == null or _crowd_gpu.is_empty() or _ev("FM3_STATIC_CROWD") == "0" or _crowd_sd > 0.0 or _crowd_anim_tex == null:
		return
	_sw.call("people_clear")
	var models := {}
	var texs := {}
	var all := PackedFloat32Array()
	var load_mesh := func(f: String) -> Mesh:
		if not FileAccess.file_exists(f):
			return null
		var d := GLTFDocument.new()
		var st := GLTFState.new()
		if d.append_from_file(f, st) != OK:
			return null
		var sc := d.generate_scene(st)
		var mi := sc.find_children("*", "MeshInstance3D", true, false)
		var m: Mesh = (mi[0] as MeshInstance3D).mesh if not mi.is_empty() else null
		sc.free()
		return m
	for g_ in _crowd_gpu:
		var stem: String = g_[0]
		var mid: Mesh = g_[1]
		var shape := stem.trim_suffix("_1").trim_suffix("_2")  # (a figure's two files differ in the texture alone)
		if not models.has(shape):
			var full: Mesh = load_mesh.call(stem + ".gltf")
			var mid2: Mesh = load_mesh.call(stem + "_lod2.gltf")  # (g_[1] is level 3 on the tracks with over 8000 people)
			if mid2 != null:
				mid = mid2
			if _sw.has_method("people_add_levels"):
				models[shape] = int(_sw.call("people_add_levels", [full if full != null else mid, mid, load_mesh.call(stem + "_lod3.gltf"),
					load_mesh.call(stem + "_lod5.gltf"), load_mesh.call(stem + "_lod6.gltf")]))
			else:
				models[shape] = int(_sw.call("people_add_model", full if full != null else mid, mid, load_mesh.call(stem + "_lod3.gltf")))
		var tx: Texture2D = ((g_[1] as Mesh).surface_get_material(0) as BaseMaterial3D).albedo_texture
		if not texs.has(stem):
			texs[stem] = int(_sw.call("people_add_texture", tx))
		var pf: PackedFloat32Array = g_[2]
		for i in pf.size() / 8:
			all.append_array(pf.slice(i * 8, i * 8 + 8))
			all.append(float(models[shape]))
			all.append(float(texs[stem]))
	var err: String = _sw.call("people_build", "res://static", all, _crowd_anim_tex, int(_crowd_gpu[0][3]), CROWD_LAYER if _ev("FM3_CROWD_SHADOWS") != "1" else 1)
	if err != "":
		push_error("static world: the crowd: " + err)
		print("world_view: static world: the crowd FAILED: " + err)
		return
	var cl := _track_crowds(_gltf_path)
	var vd := Vector3(0.492, 0.512, 0.541)
	var vl := Vector3(1.194, 1.154, 1.084)
	if not cl.is_empty():
		vd = cl[0]
		vl = cl[1]
	var lo := _ev("FM3_STATIC_CROWD_LOD")
	var px := lo.split_floats(",") if lo != "" and lo != "mid" else PackedFloat64Array([220.0, 60.0])
	_sw.call("people_set", vd, vl, float(_ev("FM3_CROWD_CHEER_M")) if _ev("FM3_CROWD_CHEER_M") != "" else 60.0, px[0], px[1], lo == "mid")
	if _sw.has_method("people_set_far"):
		# (2026-12-13: the game's 37- and 11-triangle levels for the far stands: a person of 20 pixels had 149 triangles.
		# FM3_STATIC_CROWD_FAR=<px>,<px>; "0,0": not)
		var far_ := _ev("FM3_STATIC_CROWD_FAR").split_floats(",") if _ev("FM3_STATIC_CROWD_FAR") != "" else PackedFloat64Array([24.0, 5.0])
		_sw.call("people_set_far", far_[0], far_[1])
	_sw.call("people_time", _game_time * 30.0)
	_sw_people = true
	_static_people_show()
	print("world_view: static world: %d people, %d figures, %d textures" % [all.size() / 10, models.size(), texs.size()])


func _static_people_show() -> void:
	for n in _crowd_nodes:
		if is_instance_valid(n):
			(n as Node3D).visible = not (_sw_on and _sw_people)


# Horizon cards the game draws only beyond a distance (2026-12-12, extras fm3_beyond from fm3_track_export.py: LeMans' BGmatte,
# Amalfi's Matte; their near model is a dummy under the ground): hidden while the camera is nearer. The game's own metres:
# no detail level, so not scaled by the resolution.
var _beyond_nodes: Array = []  # [MeshInstance3D, metres, hidden now]


func _beyond_update() -> void:
	if _beyond_nodes.is_empty() or _cam == null:
		return
	var at := _cam.global_position
	var changed := false
	for e in _beyond_nodes:
		if not is_instance_valid(e[0]):
			continue
		var mi: MeshInstance3D = e[0]
		var near_: bool = at.distance_to(mi.global_transform * mi.get_aabb().get_center()) < float(e[1])
		if near_ != bool(e[2]):
			e[2] = near_
			changed = true
			# (through the layers: visible stays the layouts' and the PVS's)
			if near_:
				mi.set_meta("fm3_beyond_layers", mi.layers)
				mi.layers = 0
			else:
				mi.layers = int(mi.get_meta("fm3_beyond_layers", 1))
	if changed:
		_static_hidden()


# The nodes the layout or the game's PVS hides, handed to FM3Static (after either changed).
# (2026-12-20) again: the nodes' own visibility looked at again (a layout change, the build), not at each new PVS cell
var _sw_base := PackedByteArray()


func _static_hidden(again := true) -> void:
	if _sw == null:
		return
	if again or _sw_base.size() != _sw_nodes.size():
		_sw_base.resize(_sw_nodes.size())
		for i in _sw_nodes.size():
			var mi = _sw_nodes[i]
			_sw_base[i] = 0 if is_instance_valid(mi) and (mi as MeshInstance3D).is_visible_in_tree() else 1
	var h := _sw_base.duplicate()
	for mi in _pvs_hidden:
		if is_instance_valid(mi) and (mi as Node).has_meta("fm3_sw"):
			h[int((mi as Node).get_meta("fm3_sw"))] = 1
	for e in _beyond_nodes:
		if bool(e[2]) and is_instance_valid(e[0]) and (e[0] as Node).has_meta("fm3_sw"):
			h[int((e[0] as Node).get_meta("fm3_sw"))] = 1
	_sw.call("set_hidden", h)


# The opaque draw order (2026-12-12): Godot sorts opaque surfaces by priority, then by shader / material, not by distance,
# so the road, hills and sky were shaded in full behind the cockpit and the cars. With _track_order on: everything else
# first (cars, cockpit: priority 0), the opaque track after it (1), the sky dome last (2), each then rejected by the depth
# already there. The cut-outs and blends keep 0 (the transparent pass sorts by priority before distance).
# FM3_TRACK_ORDER=0 off; FM3_ORDER_TOGGLE=1 a same-boot A/B.
var _track_order := _ev("FM3_TRACK_ORDER") != "0"
var _sky_mats: Array = []


func _track_order_apply() -> void:
	var n_ := 0
	for e_ in _track_vmats:
		if is_instance_valid(e_[0]) and (e_[1] == BAKED_SHADER or e_[1] == BLEND_SHADER):
			(e_[0] as ShaderMaterial).render_priority = 1 if _track_order else 0
			n_ += 1
	if _sky_mats.is_empty() and _scene != null:
		for m_ in _scene.find_children("*", "MeshInstance3D", true, false):
			var sm_ := (m_ as MeshInstance3D).get_active_material(0) if (m_ as MeshInstance3D).mesh != null else null
			if sm_ is ShaderMaterial and (sm_ as ShaderMaterial).shader == SKY_SHADER:
				_sky_mats.append(sm_)
	for m_ in _sky_mats:
		(m_ as ShaderMaterial).render_priority = 2 if _track_order else 0
	print("world_view: opaque order %s: %d track materials, %d sky" % ["cars, track, sky" if _track_order else "Godot's", n_, _sky_mats.size()])


func _track_variants_commit() -> void:
	var nc_ := 0
	var nn_ := 0
	for e_ in _track_vmats:
		if is_instance_valid(e_[0]):
			(e_[0] as ShaderMaterial).shader = _track_variant(e_[1], bool(e_[2]) and _track_cull_on, bool(e_[3]) and _track_nosh_on and _track_nosh_valid,
				int(e_[4]) if _track_modeconst_on else -1)
			nc_ += int(bool(e_[2]))
			nn_ += int(bool(e_[3]))
	print("world_view: track shader variants: %d materials, %d one-sided (cull %s), %d without the cars' shadow (%s)" % [
		_track_vmats.size(), nc_, str(_track_cull_on), nn_, str(_track_nosh_on) if _track_nosh_valid else "no marks in this scene"])


static func _cshadow_mark(m: BaseMaterial3D) -> bool:
	return m.has_meta("extras") and m.get_meta("extras") is Dictionary and bool(m.get_meta("extras").get("fm3_cshadow", false))


static func _cov_mark(sm: ShaderMaterial, m: BaseMaterial3D) -> void:
	# (how the game cuts this shader out, fm3_track_export extras fm3_cov: read by the static renderer, draw_frag.glsl)
	if m.has_meta("extras") and m.get_meta("extras") is Dictionary and m.get_meta("extras").has("fm3_cov"):
		sm.set_shader_parameter("coverage", int(m.get_meta("extras")["fm3_cov"]))


# Alpha-to-coverage only on the thin cut-outs (fm3_track_export.py extras fm3_a2c: chain / tree / bush / treecard
# shaders); on every cut-out it drew Fujimi's mountain cards' mid alpha translucent (2026-12-02). FM3_A2C_ALL=1: all.
static func _a2c_mat(m: BaseMaterial3D) -> bool:
	if _ev("FM3_A2C_ALL") == "1":
		return true
	return m.has_meta("extras") and m.get_meta("extras") is Dictionary and bool(m.get_meta("extras").get("fm3_a2c", false))


# The baked world's cut-outs (fm3_baked.gdshader, 2026-11-30): tests FM3_ALPHA_MIP_K=<k> (0 = alpha as before).
static func _cutout_tests(sm: ShaderMaterial) -> void:
	if _ev("FM3_SHOW_ALPHA") in ["1", "2"]:
		sm.set_shader_parameter("show_alpha", int(_ev("FM3_SHOW_ALPHA")))
	if _ev("FM3_ALPHA_CUT") != "":  # (tests: the cut-outs' alpha threshold; the game's alpha ref is 16 / 255)
		sm.set_shader_parameter("alpha_cut", float(_ev("FM3_ALPHA_CUT")))
	if _ev("FM3_ALPHA_MIP_K") != "":
		sm.set_shader_parameter("alpha_mip_k", float(_ev("FM3_ALPHA_MIP_K")))
	# the cut-outs at the game's track bias (-1.1875): with alpha-to-coverage the GP's chain-link fences read as the
	# game's mesh (live A/B 2026-12-01: coverage + bias 19.7 / 22.6 / 17.4, plain cut + bias 20.1 / 22.9 / 17.5, old
	# 20.0 / 22.6 / 19.0; coverage alone made thin wires vanish). FM3_CUT_BIAS=<b> tests
	# (2026-12-14: where the scene knows the shader's own, that one: trees and bushes -0.375, or their leaves thin out)
	if _ev("FM3_CUT_BIAS") != "" or not sm.has_meta("fm3_bias"):
		sm.set_shader_parameter("tex_bias", float(_ev("FM3_CUT_BIAS")) if _ev("FM3_CUT_BIAS") != "" else -1.1875)


# Name tags (_hud_feed): the capitals' pixel height at 1440 lines = TAG_A + TAG_B / metres, clamped (fitted on the game's
# CrownJewel grid: 24 px at 12 m, 20-21 px at 24-48 m: nearly constant on screen); TAG_LIFT metres above the roof.
const TAG_A := 18.75
const TAG_B := 63.0
const TAG_MIN := 12.0
const TAG_MAX := 40.0
const TAG_LIFT := 0.15  # (0.35: J.Kim 3 px and the far names 10-25 px above the game's)
const TAG_RANGE := 250.0
var _car_top := {}  # car -> its library body's top (car space, metres)
var _tag_logged := {}
# The race HUD (fm3_hud.gd): made on the first live frame, fed the stream's telemetry and the cars' positions.
var _hud_last_us := -1000000
var _hud_hz_override := -1  # (FM3_HUDHZ_TOGGLE)
var _tcull_on := false  # (FM3_TRACKCULL_TOGGLE: the track shaders culling back faces)
var _hud_tags_shown := false


func _hud_feed(player: int, moves: Dictionary) -> void:
	if _ev("FM3_HUD") == "0":
		return
	if _hud == null:
		var layer := CanvasLayer.new()
		layer.layer = 100  # (over the exposure pass, layer 90: the HUD is not exposed)
		_hud = load("res://viewer/fm3_hud.gd").new()
		layer.add_child(_hud)
		root.add_child(layer)
	var pos := {}
	for car in moves:
		var o: Vector3 = (moves[car] as Transform3D) * ((_car_inv[car] as Transform3D).affine_inverse().origin)
		pos[car] = Vector2(o.x, o.z)
	# The opponents' name tags (2026-11-30; the game's red names over the cars in view, FM3N v2's driver): a point
	# TAG_LIFT above each car's roof (its library body's top in car space), projected with the drawn camera; the size by
	# distance (TAG_A / TAG_B).
	var tags := []
	var cam3: Camera3D = root.get_camera_3d()
	if cam3 != null and _ev("FM3_NAME_TAGS") != "0":
		var vh := float(root.get_visible_rect().size.y)
		for car in moves:
			if car == player or not _car_names.has(car) or String(_car_names[car].get("driver", "")) == "" or not _car_inv.has(car):
				continue
			var top := float(_car_top.get(car, 1.3)) + TAG_LIFT
			var w3: Vector3 = (moves[car] as Transform3D) * ((_car_inv[car] as Transform3D).affine_inverse() * Vector3(0.0, top, 0.0))
			if cam3.is_position_behind(w3):
				continue
			var d: float = cam3.global_position.distance_to(w3)
			if d > TAG_RANGE:
				continue
			if not _tag_logged.has(car):
				_tag_logged[car] = true
				print("world_view: name tag %s on %s at %.1f m" % [_car_names[car]["driver"], _car_names[car]["name"], d])
			tags.append([cam3.unproject_position(w3), String(_car_names[car]["driver"]), clampf(TAG_A + TAG_B / maxf(d, 1.0), TAG_MIN, TAG_MAX) * vh / 1440.0, d])
		tags.sort_custom(func(a, b): return float(a[3]) > float(b[3]))  # (far first, the near ones on top)
	# (2026-12-08: the hud_hz option: the gauges and map fed and redrawn at most n times a second, the last picture kept
	# between; the name tags every frame (the user: they follow their cars at the full rate))
	var hhz_ := _hud_hz_override if _hud_hz_override >= 0 else int(_opt("hud_hz", "FM3_HUD_HZ"))
	if hhz_ > 0:
		var now_us_ := Time.get_ticks_usec()
		if now_us_ - _hud_last_us < 1000000 / hhz_:
			if not tags.is_empty() or _hud_tags_shown:
				_hud.call("feed_tags", tags)
			_hud_tags_shown = not tags.is_empty()
			return
		_hud_last_us = now_us_
	_hud_tags_shown = not tags.is_empty()
	_hud.call("feed", {"speed": _player_speed, "rpm": _engine_rpm, "redline": _engine_redline, "gear": _player_gear,
		"throttle": maxf(_player_throttle, 0.0), "brake": maxf(_player_brake, 0.0), "cars": pos, "player": player,
		"info": "game frames every %.1f ms" % (_frame_dt * 1000.0),
		"place": _race_place, "lap": _race_laps if _race_clock >= 0.0 else -1, "total_laps": _lap_total, "race_time": _race_hud_time if _race_hud_valid else ((_race_clock if _race_started else 0.0) if _race_clock >= 0.0 else -1.0),
		"lap_time": _race_clock - _race_lap_start if _race_clock >= 0.0 and _race_laps >= 1 else -1.0,
		"last_lap": _race_last_lap, "best_lap": _race_best_lap, "track": _gltf_path.get_file().get_basename(), "tags": tags, "outline": _ai_outline})


# The AI cars' paint reflecting the per-frame cube too (2026-11-26 late: the game's AI paint reads a near-field dynamic
# cube through its "static" slot t7, not the track's static car cube; LIVE.md). FM3_AI_LIVE=0: the static cube again.
func _ai_live(sm: ShaderMaterial) -> bool:
	# (2026-12-13: the static cube again, for everything on the other cars, as the constant's name says (useStaticCubeMap): seven frames
	# in the race on six tracks, the pixels that differ: error 27.8 -> 26.1 on paint, 25.3 -> 23.6, 17.7 -> 15.7, 31.1 -> 29.6 ...; a red
	# door 67/5/8 -> 79/11/15 against the game's 83/9/14, its rear window 50/60/51 -> 70/82/71 against 68/85/87. The live cube had
	# been chosen on the starting grid of 11-25, where the game fills that slot with a cube of the moment.) FM3_AI_LIVE=1: the live cube
	if _ev("FM3_AI_LIVE") != "1" and not (_ev("FM3_AI_LIVE") == "glass" and sm.shader == CARGLASS_SHADER):
		return false
	return sm.shader == CARPAINT_SHADER or sm.shader == CARGLASS_SHADER or sm.shader == CHROME_SHADER \
		or (sm.shader == CARSOLID_SHADER and bool(sm.get_shader_parameter("refl_on")))


# The track's TrackSettings <Crowds> dark / light colours (<track>_track.json 'Crowds'): [dark, light], or [] (the
# shader's CrownJewel values then).
func _track_crowds(gltf_path: String) -> Array:
	var f := gltf_path.get_basename() + "_track.json"
	var t = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else null
	if not (t is Dictionary and t.has("Crowds") and t["Crowds"] is Dictionary):
		return []
	var d: Array = t["Crowds"].get("dark", [0.492, 0.512, 0.541])
	var l: Array = t["Crowds"].get("light", [1.194, 1.154, 1.084])
	return [Vector3(d[0], d[1], d[2]), Vector3(l[0], l[1], l[2])]


# The track's SHLighting top / bottom / dir colours (<track>_track.json 'SH'), or {} when it has none.
var _track_json_cache := {}


# The scene's <track>_track.json (fm3_track_export.py: the track's TrackSettings light), read once; {} if none.
func _track_json() -> Dictionary:
	if not _track_json_cache.has(_gltf_path):
		var f := _gltf_path.get_basename() + "_track.json"
		var t = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else null
		_track_json_cache[_gltf_path] = t if t is Dictionary else {}
	return _track_json_cache[_gltf_path]


static func _v3(a) -> Vector3:
	return Vector3(float(a[0]), float(a[1]), float(a[2])) if a is Array and a.size() >= 3 else Vector3.ZERO


func _track_sh(gltf_path: String) -> Dictionary:
	var f := gltf_path.get_basename() + "_track.json"
	var t = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else null
	if not (t is Dictionary and t.has("SH") and t["SH"] is Dictionary):
		return {}
	var r := {}
	for k in ["top", "bottom", "dir"]:
		var a: Array = t["SH"].get(k, [0.0, 0.0, 0.0])
		r[k] = Vector3(a[0], a[1], a[2])
	return r


func _car_material(shader: Shader, m: BaseMaterial3D, gltf_path: String, env: String, names: Array) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = shader
	_car_mats.append(sm)
	sm.set_shader_parameter("albedo_color", _vec4(m.albedo_color))
	sm.set_shader_parameter("metallic", m.metallic)
	# (the live cube's faces: materials made after the cube, the library cars, had none bound, and the player's
	# paint read the samplers' default, a flat env of 1: a grey haze over the whole car; 2026-11-25)
	for k_ in _live_cube_texs.size():
		sm.set_shader_parameter("live%d" % k_, _live_cube_texs[k_])
	sm.set_shader_parameter("live_hdr", _live_cube_hdr())
	if m.albedo_texture != null:
		sm.set_shader_parameter("albedo_tex", m.albedo_texture)
	var cube := _env_cube(gltf_path, gltf_path.get_file().get_basename() + "_tex")
	sm.set_shader_parameter("has_env", cube != null)
	if (shader == CARPAINT_SHADER or shader == CARGLASS_SHADER) and cube != null:
		# the static cube's own scale (fm3_track_export.py envcube.json: its fetch constant's exponent adjust; x2 on
		# every race track but CrownJewel, x1 there; scenes exported before it get x2)
		sm.set_shader_parameter("static_cube_gain", _env_cube_gain(gltf_path) * _static_k())
	if cube != null:
		sm.set_shader_parameter("env_cube", cube)
	if shader == CARGLASS_SHADER and _ev("FM3_PLAYER_ENV") != "":
		sm.set_shader_parameter("player_env", float(_ev("FM3_PLAYER_ENV")))
	if shader == CARGLASS_SHADER and _ev("FM3_GLASS_SPEC") != "":
		sm.set_shader_parameter("spec_weight", float(_ev("FM3_GLASS_SPEC")))
	if shader == CARGLASS_SHADER and _ev("FM3_LIVE_GLASS") == "0":
		sm.set_shader_parameter("live_glass", false)
	if shader == CARGLASS_SHADER and _ev("FM3_LIVE_GLASS_SCALE") != "":
		sm.set_shader_parameter("live_glass_scale", float(_ev("FM3_LIVE_GLASS_SCALE")))
	var v := _ev(env)
	if v != "":
		var f := v.split_floats(",")
		for k in mini(f.size(), names.size()):
			sm.set_shader_parameter(names[k], f[k])
	if shader == CARPAINT_SHADER:
		# the track's car light (2026-11-25): the paint was fitted on CrownJewel; the game lights cars with each track's
		# SHDir (sun, the paint shader's c179) and SHTop (the vertex SH sky), so both scale by the track's against
		# CrownJewel's (<track>_track.json 'SH', fm3_track_export.py). FM3_NO_TRACK_CAR_LIGHT=1: off.
		var cl := _car_light_ratio(gltf_path)
		if not cl.is_empty():
			var sun_d = RenderingServer.shader_get_parameter_default(shader.get_rid(), "sun")
			var amb_d = RenderingServer.shader_get_parameter_default(shader.get_rid(), "ambient")
			if sun_d is Vector3 and amb_d is Vector3:
				sm.set_shader_parameter("sun", (sun_d as Vector3) * (cl[0] as Vector3))
				sm.set_shader_parameter("ambient", (amb_d as Vector3) * (cl[1] as Vector3))
		# the game's car ambient (fm3_carpaint.gdshader game_amb, 2026-11-26): the track's SHTop / SHBottom through the
		# vertices' baked sky transfer. FM3_GAME_AMB=0: the fitted ambient; FM3_GAME_AMB_K: a test scale.
		var shs := _track_sh(gltf_path)
		if not shs.is_empty() and _ev("FM3_GAME_AMB") != "0":
			sm.set_shader_parameter("game_amb", true)
			sm.set_shader_parameter("sh_top", shs["top"])
			sm.set_shader_parameter("sh_bottom", shs["bottom"])
			if _ev("FM3_GAME_SUN") != "0":
				sm.set_shader_parameter("game_sun", true)
				sm.set_shader_parameter("sh_dir", shs["dir"])
			if _ev("FM3_GAME_AMB_K") != "":
				sm.set_shader_parameter("game_amb_k", float(_ev("FM3_GAME_AMB_K")))
		# the game's paint reflection (fm3_carpaint.gdshader game_refl; LIVE.md "Car paint reflection"):
		# FM3_OLD_PAINT_REFL=1 = the older fitted term (A/B); FM3_PAINT_ENV=<static cube gain>,<live cube scale>
		if _ev("FM3_ENV_FLIP") != "":
			var ef := _ev("FM3_ENV_FLIP").replace("_", ",").split_floats(",")  # (tests: the static cube's axis flips)
			sm.set_shader_parameter("env_flip", Vector3(ef[0], ef[1], ef[2]))
		if _ev("FM3_ENV_YAW") != "":
			sm.set_shader_parameter("env_yaw", float(_ev("FM3_ENV_YAW")))
		if _ev("FM3_SPEC_AA") != "":
			sm.set_shader_parameter("spec_aa", float(_ev("FM3_SPEC_AA")))
		if _ev("FM3_ENV_LOD") != "":
			sm.set_shader_parameter("env_lod", float(_ev("FM3_ENV_LOD")))  # (tests: the static cube's blur level)
		if _ev("FM3_PAINT_DEBUG") != "":
			sm.set_shader_parameter("debug_out", int(_ev("FM3_PAINT_DEBUG")))
		if _ev("FM3_OLD_PAINT_REFL") != "":
			sm.set_shader_parameter("game_refl", false)
		var pe := _ev("FM3_PAINT_ENV").replace("_", ",").split_floats(",")
		if pe.size() >= 1 and _ev("FM3_PAINT_ENV") != "":
			sm.set_shader_parameter("game_env_gain", pe[0])
		if pe.size() >= 2:
			sm.set_shader_parameter("game_live_scale", pe[1])
	for extra in [["_AMB", "ambient"], ["_GROUND", "ambient_ground"], ["_SUN", "sun"]]:
		var e := _ev(env + extra[0])
		if e != "":
			var c := e.split_floats(",")
			sm.set_shader_parameter(extra[1], Vector3(c[0], c[1], c[2]))
	if shader == CARLENS_SHADER:
		# the lens's reflection over its filter (fm3_lensrefl.gdshader)
		var rp := ShaderMaterial.new()
		rp.shader = load("res://viewer/fm3_lensrefl.gdshader")
		rp.set_shader_parameter("has_env", cube != null)
		if cube != null:
			rp.set_shader_parameter("env_cube", cube)
		rp.render_priority = 2  # (after every lens filter: a later multiply took the reflection out again)
		# the diffusing plastic between them (fm3_lenscloud.gdshader; its colour copied in _lens_sync)
		var cl := ShaderMaterial.new()
		cl.shader = load("res://viewer/fm3_lenscloud.gdshader")
		cl.render_priority = 1
		cl.next_pass = rp
		sm.next_pass = cl
	return sm


# The live reflection cube (--live-cube N, default 128 px a face; 0 = the layout's static cube): six cameras at the
# player car render the scene into viewports each frame, as the game renders its car reflection cube each frame; the
# car paint and glass shaders look it up (fm3_livecube.gdshaderinc). Car meshes are on render layer 2, which the cube's
# cameras leave out (a car would otherwise reflect its own cabin).
const LIVE_DIRS = [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]  # +x -x +y -y +z -z
const LIVE_UPS = [Vector3.UP, Vector3.UP, Vector3.FORWARD, Vector3.BACK, Vector3.UP, Vector3.UP]  # (+y: up -z; -y: up +z)
var _live_cube_size := 128
# Faces rendered per frame (round-robin; the others keep their last picture). The six faces cost ~40% of the live
# frame on the capture-free CrownJewel (RX 6650 XT, 720p: 32 fps with the cube, 52 without, 2026-11-24).
# 2 since 2026-11-27 (the optimization pass: the viewer is bound by Godot's draw-call submission on the CPU, ~5,800 draw
# calls a frame of which each face draws the whole scene again; MSAA, shadows and the crowd's 36 M triangles changed
# nothing): 6 faces 31-32 fps, 2 faces 44-46, 1 face 45-51 (frozen CrownJewel race, stage B); each face is renewed
# every third frame, ~15 times a second. --live-cube-faces 6 / FM3_LIVE_CUBE=128,6: every face every frame.
var _live_cube_faces := 2
var _live_cube_next := 0
var _live_cube_msaa := 0  # (--live-cube-msaa: the game draws its car cube's faces with 4x MSAA)
var _live_cube_vps := []
var _live_cube_cams := []
var _live_cube_texs := []  # (the six faces, for car materials made after the cube: the library cars)
var _car_mats := []


static func _live_cube_hdr() -> bool:
	return _ev("FM3_LIVE_CUBE_HDR") == "1"


func _make_live_cube(at: Vector3) -> void:
	var texs := []
	# (tests: FM3_LIVE_CUBE=<size>,<faces a frame>,<msaa 0/2/4/8> overrides the options)
	var lc := _ev("FM3_LIVE_CUBE").split_floats(",")
	if _ev("FM3_LIVE_CUBE") != "" and lc.size() >= 1:
		_live_cube_size = int(lc[0])
		if lc.size() >= 2:
			_live_cube_faces = clampi(int(lc[1]), 1, 6)
		if lc.size() >= 3:
			_live_cube_msaa = int(lc[2])
	for k in 6:
		var vp := SubViewport.new()
		vp.size = Vector2i(_live_cube_size, _live_cube_size)
		vp.msaa_3d = {2: Viewport.MSAA_2X, 4: Viewport.MSAA_4X, 8: Viewport.MSAA_8X}.get(_live_cube_msaa, Viewport.MSAA_DISABLED)
		# (FM3_LIVE_CUBE_HDR=1: the faces kept in floating point, values above 1 not clipped; the game's car cube is
		# stored at 1/8 and read x8, so its bright clouds go far above 1)
		vp.use_hdr_2d = _live_cube_hdr()
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if _live_cube_faces >= 6 else SubViewport.UPDATE_ONCE
		_live_cube_vps.append(vp)
		vp.positional_shadow_atlas_size = 0
		vp.mesh_lod_threshold = 4.0  # (small faces: coarser LODs are fine)
		var c := Camera3D.new()
		c.fov = 90.0
		c.keep_aspect = Camera3D.KEEP_HEIGHT
		c.near = 0.05
		c.far = float(_ev("FM3_LIVE_CUBE_FAR")) if _ev("FM3_LIVE_CUBE_FAR") != "" else 3000.0  # (tests: the cube cameras' far plane)
		c.cull_mask = 0xFFFFF & ~2 & ~COCKPIT_LAYER & ~CROWD_LAYER & ~CUBE_SKIP_LAYER & ~HUD_MIRROR_LAYER  # (not layer 2: the cars; nor the cockpits, nor the crowd)
		c.add_to_group("fm3_side_view")  # (the shadowless sun, _sun_layers)
		if _sun_layers_on:
			c.cull_mask = (c.cull_mask & ~SUN_MAIN_LAYER) | SUN_AUX_LAYER
		vp.add_child(c)
		root.add_child(vp)
		_live_cube_cams.append(c)
		texs.append(vp.get_texture())
	_live_cube_texs = texs
	if _ev("FM3_OCCLUDERS") == "1" and _ev("FM3_OCC_CUBE") != "0":
		for vp_ in _live_cube_vps:
			(vp_ as Viewport).use_occlusion_culling = true
	_place_live_cube(at)
	_live_player = -2  # (has_live: the player's car only, set in _show_drawn)
	for sm in _car_mats:
		for k in 6:
			(sm as ShaderMaterial).set_shader_parameter("live%d" % k, texs[k])
		(sm as ShaderMaterial).set_shader_parameter("live_hdr", _live_cube_hdr())
	print("world_view: live reflection cube, %d px a face, at %s" % [_live_cube_size, at])


# (2026-12-09) The cube redrawn by distance (option "cube_step" in options_default.json / user://fm3_options.json,
# FM3_CUBE_STEP=<m>; 0 = by refresh rate as before): a whole cube (six faces, at most the rate's faces a frame) each time
# the player's car has moved that far from the last one's centre, nothing in between. In-car on one screen the cube's
# faces cost ~0.3 ms of CPU a frame (Tracy 2026-12-09); with 5 m steps at 200 km/h about a sixth of the faces. The
# reflection then moves in steps of that distance. FM3_CUBESTEP_TOGGLE=1: same-boot A/B (FM3_CUBE_STEP or 5 m vs 0).
var _cube_step_at := Vector3(INF, INF, INF)
var _cube_step_left := 0
var _cubestep_mode := -1  # (FM3_CUBESTEP_TOGGLE: 1 by distance, 0 by rate; -1 the option)


func _cube_step_m() -> float:
	if _cubestep_mode == 0:
		return 0.0
	var v = _opt("cube_step", "FM3_CUBE_STEP")
	var m_ := float(v) if v != null else 0.0
	if _cubestep_mode == 1 and m_ <= 0.0:
		m_ = 5.0
	return m_


func _place_live_cube(at: Vector3) -> void:
	if _feed_mode == 1:
		return  # (the game's frames cover the window: no cube faces drawn meanwhile, _game_feed_read)
	var step_ := _cube_step_m()
	if step_ > 0.0 and not _live_cube_vps.is_empty():
		if _cube_step_left == 0 and at.distance_to(_cube_step_at) >= step_:
			_cube_step_at = at
			_cube_step_left = 6
		var nf_ := 1
		var hz2_ := float(_ev("FM3_CUBE_HZ")) if _ev("FM3_CUBE_HZ") != "" else 60.0
		var fps2_ := Engine.get_frames_per_second()
		if hz2_ > 0.0 and fps2_ > 30.0:
			nf_ = clampi(int(round(6.0 * hz2_ / fps2_)), 1, _live_cube_faces)
		nf_ = mini(nf_, _cube_step_left)
		for j in nf_:
			(_live_cube_vps[_live_cube_next] as SubViewport).render_target_update_mode = SubViewport.UPDATE_ONCE
			_live_cube_next = (_live_cube_next + 1) % 6
		_cube_step_left -= nf_
		for k in _live_cube_cams.size():
			var c0: Camera3D = _live_cube_cams[k]
			c0.global_transform = Transform3D(Basis(), _cube_step_at).looking_at(_cube_step_at + LIVE_DIRS[k], LIVE_UPS[k])
		return
	if _live_cube_faces < 6 and not _live_cube_vps.is_empty():
		# (2026-12-06) the faces a frame from a refresh rate, not a fixed count: the game redraws its car cube three faces
		# a game frame (every ~8.3 ms), ~60 whole cubes a second; 2 faces at today's ~170 fps is ~57. At higher frame rates
		# the same 2 faces would redraw the cube faster than the game does (120 a second at 360 fps): faces =
		# round(6 x FM3_CUBE_HZ / fps), 1..the configured count (FM3_CUBE_HZ default 60; 0 = the fixed count as before).
		var n_faces := _live_cube_faces
		var hz_ := float(_ev("FM3_CUBE_HZ")) if _ev("FM3_CUBE_HZ") != "" else 60.0
		if _cubehz_mode == 1:
			hz_ *= 0.5  # (FM3_CUBEHZ_TOGGLE, a measurement)
		var fps_ := Engine.get_frames_per_second()
		if hz_ > 0.0 and fps_ > 30.0:
			n_faces = clampi(int(round(6.0 * hz_ / fps_)), 1, _live_cube_faces)
		if _cubeoff_mode == 1:
			n_faces = 0  # (FM3_CUBEOFF_TOGGLE, a measurement: the faces kept as they are, none drawn)
		for j in n_faces:
			(_live_cube_vps[_live_cube_next] as SubViewport).render_target_update_mode = SubViewport.UPDATE_ONCE
			_live_cube_next = (_live_cube_next + 1) % 6
	for k in _live_cube_cams.size():
		var c: Camera3D = _live_cube_cams[k]
		c.global_transform = Transform3D(Basis(), at).looking_at(at + LIVE_DIRS[k], LIVE_UPS[k])


# The in-car driver's arms and hands (2026-11-27, PLAN-NEXT 3; tools/fm3_driver.py, Media\Cars\Driver\Driver.skinbin
# in its bind pose): added to each library car as cockpit parts (shown in the in-car view only), moved so its hands'
# midpoint meets the midpoint of the car's own grips (<car>_anchors.json, tools/fm3_car_anchors.py); the two hands turn
# with the steering wheel (the car's steering needle), the arms stay. FM3_DRIVER=0 off. (The game also animates the arms
# by the steering lock and sways the body: Granny files, Oodle1, not decoded.)
var _driver_meshes := {}  # node name -> ArrayMesh (driver.gltf, loaded once)
var _driver_mid := Vector3.ZERO
var _driver_fp_meshes := {}  # the first-person arms (out/cars/driver_fp), for the cockpit copy
var _driver_fp_mid := Vector3.ZERO
var _fp_own_cache := {}  # path -> {meshes, steer} (a car's own steering-posed arms) or {}
var _fp_steer_parts := []  # [MeshInstance3D, stick values of its blend shapes]


func _fp_own_arms(path: String) -> Dictionary:
	if _fp_own_cache.has(path):
		return _fp_own_cache[path]
	var res := {}
	if FileAccess.file_exists(path):
		var info = JSON.parse_string(FileAccess.get_file_as_string(path.get_base_dir().path_join("driver.json")))
		var doc := GLTFDocument.new()
		var st := GLTFState.new()
		if info is Dictionary and info.has("steer") and doc.append_from_file(path, st) == OK:
			var sc := doc.generate_scene(st)
			var ms := {}
			for mi in sc.find_children("driver_*", "MeshInstance3D", true, false):
				ms[String(mi.name)] = (mi as MeshInstance3D).mesh
			sc.free()
			res = {"meshes": ms, "steer": info["steer"]}
	_fp_own_cache[path] = res
	return res


# The player's steering-posed arms (2026-11-30): blend shape weights from the streamed stick (FM3E's lx), piecewise
# linear between the captured stick values and the base pose at 0.
func _update_fp_steer() -> void:
	if _fp_steer_parts.is_empty():
		return
	var s := clampf(_steer, -1.0, 1.0)
	for e in _fp_steer_parts:
		var mi := e[0] as MeshInstance3D
		if not is_instance_valid(mi) or not mi.is_visible_in_tree() or mi.mesh == null:
			continue
		var vals: Array = e[1]
		var knots: Array = vals.duplicate()
		knots.append(0.0)
		knots.sort()
		var lo := 0
		while lo < knots.size() - 2 and s > float(knots[lo + 1]):
			lo += 1
		var k0 := float(knots[lo])
		var k1 := float(knots[lo + 1])
		var a := clampf((s - k0) / maxf(k1 - k0, 1e-6), 0.0, 1.0)
		for i in vals.size():
			var v := float(vals[i])
			var w := 0.0
			if is_equal_approx(v, k0):
				w = 1.0 - a
			elif is_equal_approx(v, k1):
				w = a
			mi.set_blend_shape_value(i, w)


func _attach_driver(scene_: Node, base: String, nd: Dictionary) -> void:
	if _ev("FM3_DRIVER") == "0":
		return
	var an_path := base + "_anchors.json"
	var dpath := _gltf_path.get_base_dir().path_join("../cars/%s/driver.gltf" % (_ev("FM3_DRIVER_DIR") if _ev("FM3_DRIVER_DIR") != "" else "driver")).simplify_path()
	if not FileAccess.file_exists(an_path) or not FileAccess.file_exists(dpath):
		return
	if _driver_meshes.is_empty():
		var doc := GLTFDocument.new()
		var st := GLTFState.new()
		if doc.append_from_file(dpath, st) != OK:
			return
		var sc := doc.generate_scene(st)
		for mi in sc.find_children("driver_*", "MeshInstance3D", true, false):
			_driver_meshes[String(mi.name)] = (mi as MeshInstance3D).mesh
		sc.free()
		var info = JSON.parse_string(FileAccess.get_file_as_string(dpath.get_base_dir().path_join("driver.json")))
		if info is Dictionary:
			var md: Array = info["mid"]
			_driver_mid = Vector3(md[0], md[1], md[2])
	var an = JSON.parse_string(FileAccess.get_file_as_string(an_path))
	if not an is Dictionary:
		return
	var gl: Array = an["grip_l"]
	var gr: Array = an["grip_r"]
	var grips := (Vector3(gl[0], gl[1], gl[2]) + Vector3(gr[0], gr[1], gr[2])) * 0.5
	var steer_key := ""
	for k in nd:
		if String(k).contains("steering_wheel"):
			steer_key = String(k)
			break
	# The first-person arms (2026-11-28): the game's own in-car arms, posed as it draws them on the grid
	# (tools/fm3_driver_fp.py -> out/cars/driver_fp), for the cockpit copy; the Driver.skinbin model stays the driver
	# seen in the other cars. FM3_DRIVER_FP=0: the old arms in the cockpit too.
	if _driver_fp_meshes.is_empty() and _ev("FM3_DRIVER_FP") != "0":
		var fpath := dpath.get_base_dir().path_join("../driver_fp/driver.gltf").simplify_path()
		if FileAccess.file_exists(fpath):
			var doc2 := GLTFDocument.new()
			var st2 := GLTFState.new()
			if doc2.append_from_file(fpath, st2) == OK:
				var sc2 := doc2.generate_scene(st2)
				for mi in sc2.find_children("driver_*", "MeshInstance3D", true, false):
					_driver_fp_meshes[String(mi.name)] = (mi as MeshInstance3D).mesh
				sc2.free()
				var info2 = JSON.parse_string(FileAccess.get_file_as_string(fpath.get_base_dir().path_join("driver.json")))
				if info2 is Dictionary:
					var md2: Array = info2["mid"]
					_driver_fp_mid = Vector3(md2[0], md2[1], md2[2])
				print("world_view: first-person arms from %s (%d meshes)" % [fpath, _driver_fp_meshes.size()])
	var sets := [["driver_", _driver_meshes, _driver_mid]]
	# (2026-11-30) this car's own first-person arms, posed by the game's steering animation (tools/fm3_driver_fp.py
	# --steer -> out/cars/driver_fp/<car>/: the stick-0 pose and one blend shape per captured stick value), used as they
	# are (their own pose on this car: no move to the grips) and blended by the streamed stick (_update_fp_steer).
	# FM3_DRIVER_STEER=0: the shared arms as before.
	var own := _fp_own_arms(dpath.get_base_dir().path_join("../driver_fp/%s/driver.gltf" % base.get_file().to_lower()).simplify_path())
	if not own.is_empty() and _ev("FM3_DRIVER_STEER") != "0":
		for part in own["meshes"]:
			var mi_ := MeshInstance3D.new()
			mi_.mesh = own["meshes"][part]
			mi_.name = "cockpit_driver_" + String(part).trim_prefix("driver_")
			var sm_ := (mi_.mesh as ArrayMesh).surface_get_material(0) as BaseMaterial3D
			if String(part).ends_with("_logo") and sm_ != null and sm_.albedo_texture != null:
				var lm_ := StandardMaterial3D.new()
				lm_.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				lm_.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				lm_.albedo_texture = sm_.albedo_texture
				lm_.cull_mode = BaseMaterial3D.CULL_DISABLED
				mi_.material_override = lm_
				if COCKPIT_PRT and _ev("FM3_GLOVES") != "0":
					mi_.set_meta("fm3_logo", sm_.albedo_texture)
				mi_.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			scene_.add_child(mi_)
			_fp_steer_parts.append([mi_, own["steer"]])
		print("world_view: first-person arms of %s posed by the game's steering (%d meshes, stick samples %s)" % [base.get_file(), own["meshes"].size(), own["steer"]])
		sets = [["driver_", _driver_meshes, _driver_mid]]
	else:
		sets.append(["cockpit_driver_", _driver_fp_meshes, _driver_fp_mid] if not _driver_fp_meshes.is_empty() else ["cockpit_driver_", _driver_meshes, _driver_mid])
	for set_ in sets:
		var pre_: String = set_[0]
		var meshes_: Dictionary = set_[1]
		var t: Vector3 = grips - (set_[2] as Vector3)
		for part in meshes_:
			var src: ArrayMesh = meshes_[part]
			if src == null or src.get_surface_count() == 0:
				continue
			# (copies: _surface_arrays gives the mesh's kept arrays themselves. 2026-12-08 to 12-12 the shift below was written into
			# them, so each further car's driver sat off by the sum of the earlier cars' shifts: "a driver beside the car")
			var arrays := _surface_arrays(src, 0).duplicate()
			var pv: PackedVector3Array = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
			for i in pv.size():
				pv[i] += t
			arrays[Mesh.ARRAY_VERTEX] = pv
			var am := ArrayMesh.new()
			am.add_surface_from_arrays(src.surface_get_primitive_type(0), arrays)
			am.surface_set_material(0, src.surface_get_material(0))
			# (the cockpit's copy for the player's in-car view, the car's own seen through its windows: the game draws
			# that driver in every car, vs 3fd7a3519ea31c8e, one draw a car; hidden in the player's in-car view as the
			# rest of its outside)
			var mi := MeshInstance3D.new()
			mi.mesh = am
			mi.name = pre_ + part.trim_prefix("driver_")
			var srcm := src.surface_get_material(0) as BaseMaterial3D
			if part.ends_with("_logo") and srcm != null and srcm.albedo_texture != null:
				# (the gloves' logo: the game writes its texture straight out, alpha-blended (ps 0d59116ec420c1ec;
				# fm3_driver_fp.py); kept out of the cockpit light by an override)
				var lm := StandardMaterial3D.new()
				lm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				lm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				lm.albedo_texture = srcm.albedo_texture
				lm.cull_mode = BaseMaterial3D.CULL_DISABLED
				lm.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
				mi.material_override = lm
				if pre_ == "cockpit_driver_" and COCKPIT_PRT and _ev("FM3_GLOVES") != "0":
					mi.set_meta("fm3_logo", srcm.albedo_texture)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			scene_.add_child(mi)
			# (the cockpit's hands turn with its steering wheel; the outside driver's stay: the exterior model's own
			# steering wheel is part of its interior mesh and stands, and its arms are one piece. 2026-12-05, user: "the
			# drivers' hands all rotate with my joystick but the rest of their model doesn't", every car, paused too)
			if part.begins_with("driver_hand") and steer_key != "" and pre_ == "cockpit_driver_":
				nd[String(mi.name)] = (nd[steer_key] as Dictionary).duplicate()  # (turns with the wheel)


# A library car's body meshes merged by material (2026-11-27, optimizing: the viewer is bound by draw calls and per-part
# updates; ~90 body meshes a car, 54 of them plain, in ~13 materials): the carbin_<car>_<material>_<n> meshes of one
# glTF material and one vertex layout become one mesh (named after the first, so the name rules, all by material, still
# apply; meta "dmg_src" = the glTF mesh indices merged, for the damage directions). Lamps, glass, lenses, gauges,
# mirrors, badges / emblems and reflectors stay apart (their materials are set per node). FM3_CAR_MERGE=0 off.
const CAR_MERGE_SKIP := "light|lamp|glass|lens|gauge|mirror|needle|steering|reflector|emblem|badge"


func _merge_car_body(scene_: Node, car) -> void:
	if _ev("FM3_CAR_MERGE") == "0":
		return
	var skip := RegEx.create_from_string(CAR_MERGE_SKIP)
	# (the paint booth's parts stay apart: each takes its own material, _apply_booth)
	var booth := _booth_parts(String(_car_names[car]["name"]) if _car_names.has(car) else "")
	var groups := {}  # key -> [MeshInstance3D, ...]
	for node in scene_.find_children("carbin_*", "MeshInstance3D", true, false):
		var m := node as MeshInstance3D
		if m.mesh == null or m.mesh.get_surface_count() != 1 or skip.search(String(m.name)) != null or booth.has(String(m.name)):
			continue
		var fmt: int = m.mesh.surface_get_format(0) & (Mesh.ARRAY_FORMAT_NORMAL | Mesh.ARRAY_FORMAT_TANGENT | Mesh.ARRAY_FORMAT_COLOR | Mesh.ARRAY_FORMAT_TEX_UV | Mesh.ARRAY_FORMAT_TEX_UV2 | Mesh.ARRAY_FORMAT_INDEX)
		var mat := m.mesh.surface_get_material(0)
		var key := "%d/%d/%d/%s" % [mat.get_instance_id() if mat != null else 0, fmt, m.mesh.surface_get_primitive_type(0), str(m.transform)]
		if not groups.has(key):
			groups[key] = []
		groups[key].append(m)
	var before := 0
	var after := 0
	for key in groups:
		var ms: Array = groups[key]
		before += ms.size()
		after += 1
		if ms.size() < 2:
			continue
		var first := ms[0] as MeshInstance3D
		var cat := []
		cat.resize(Mesh.ARRAY_MAX)
		var src := PackedInt32Array()
		var ranges := PackedInt32Array()  # (source mesh index, first vertex, end) triples: parts can come off (FM3P)
		var base_ := 0
		for mm in ms:
			var m := mm as MeshInstance3D
			var a := _surface_arrays(m.mesh, 0)
			var nv := (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			for t in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_TANGENT, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2]:
				if a[t] == null:
					continue
				if cat[t] == null:
					cat[t] = a[t].duplicate()
				else:
					cat[t].append_array(a[t])
			var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(nv))
			var off := PackedInt32Array()
			off.resize(idx.size())
			for i in idx.size():
				off[i] = idx[i] + base_
			if cat[Mesh.ARRAY_INDEX] == null:
				cat[Mesh.ARRAY_INDEX] = off
			else:
				cat[Mesh.ARRAY_INDEX].append_array(off)
			var nm_ := String(m.name)
			src.append(int(nm_.get_slice("_", nm_.get_slice_count("_") - 1)))
			ranges.append_array(PackedInt32Array([src[src.size() - 1], base_, base_ + nv]))
			base_ += nv
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(first.mesh.surface_get_primitive_type(0), cat)
		am.surface_set_material(0, first.mesh.surface_get_material(0))
		first.mesh = am
		first.set_meta("dmg_src", src)
		first.set_meta("src_ranges", ranges)
		for k in range(1, ms.size()):
			(ms[k] as Node).get_parent().remove_child(ms[k])
			(ms[k] as Node).queue_free()
	print("world_view: car %08X body meshes merged by material: %d -> %d" % [car, before, after])


# Visibility ranges for the track's small objects (2026-11-27, optimizing: the viewer is bound by draw calls; FM3's own
# .pvs instances carry LOD distances of 80 / 160 / 240 m for ~500 of CrownJewel's): a track mesh whose world box is at
# most FM3_VIS_SIZE m (default 6) across is hidden beyond FM3_VIS_K x its size (default 40, at least 60 m), from every
# camera (the live cube's faces too: they are at the car). FM3_VIS_K=0 off. Logs how many meshes got a range.
# Adds a body mesh's triangles to a car's shadow proxy ([vertices, indices]); false (the mesh keeps its own shadow) for
# surfaces that are not plain triangle lists or are see-through.
func _proxy_take(proxy: Array, mesh: Mesh) -> bool:
	for si in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(si) != Mesh.PRIMITIVE_TRIANGLES:
			return false
		var bm := mesh.surface_get_material(si) as BaseMaterial3D
		if bm != null and bm.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA:
			return false
	var vs: PackedVector3Array = proxy[0]
	var ix: PackedInt32Array = proxy[1]
	for si in mesh.get_surface_count():
		var a := _surface_arrays(mesh, si)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var base_ := vs.size()
		vs.append_array(v)
		var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(v.size()))
		var off := PackedInt32Array()
		off.resize(idx.size())
		for i in idx.size():
			off[i] = idx[i] + base_
		ix.append_array(off)
	proxy[0] = vs
	proxy[1] = ix
	return true


# The live cube's draws (2026-11-30, RENDERER-OPTIMIZATION.md 5: the cube's two faces a frame drew ~2,750 calls against
# the main view's ~900): track meshes whose world box is at most FM3_CUBE_MIN_SIZE m across move to CUBE_SKIP_LAYER,
# which the main views see and the cube cameras do not (a 128 px face shows little of them). Only meshes on the plain
# layer 1 (not the cars, cockpits, crowd or the DYNLIT track). Unset or 0: off.
func _cube_skip_small(scene: Node) -> void:
	var lim := float(_ev("FM3_CUBE_MIN_SIZE")) if _ev("FM3_CUBE_MIN_SIZE") != "" else 0.0
	if lim <= 0.0:
		return
	var n := 0
	var all := 0
	for node in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi.mesh == null or mi.layers != 1 or _is_car_mesh(mi) or String(mi.name).begins_with("skydome_"):
			continue
		all += 1
		var bb := (mi.global_transform if mi.is_inside_tree() else mi.transform) * mi.get_aabb()
		if bb.size.length() <= lim:
			mi.layers = CUBE_SKIP_LAYER
			n += 1
	print("world_view: %d of %d track meshes left out of the live cube (at most %.1f m across)" % [n, all, lim])


func _visibility_ranges(scene: Node) -> void:
	# (off by default since 2026-11-27 evening: on Sebring it hid 737 of 3,217 meshes, visible scenery among them, the
	# picture against the game 19.4 -> 22.5; on CrownJewel no measurable gain. FM3_VIS_K=40 to try)
	var k := float(_ev("FM3_VIS_K")) if _ev("FM3_VIS_K") != "" else 0.0
	if k <= 0.0:
		return
	var max_size := float(_ev("FM3_VIS_SIZE")) if _ev("FM3_VIS_SIZE") != "" else 6.0
	var n := 0
	var all := 0
	for node in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi.mesh == null or _is_car_mesh(mi) or String(mi.name).begins_with("skydome_") or mi.visibility_range_end > 0.0:
			continue
		all += 1
		var bb := (mi.global_transform if mi.is_inside_tree() else mi.transform) * mi.get_aabb()
		var size := bb.size.length()
		if size > max_size:
			continue
		mi.visibility_range_end = maxf(60.0, k * size)
		mi.visibility_range_end_margin = 5.0
		n += 1
	print("world_view: visibility ranges: %d of %d track meshes (at most %.1f m across, hidden beyond %.0f x their size)" % [n, all, max_size, k])


static func _is_car_mesh(mi: Node) -> bool:
	var n := String(mi.name) + " " + String(mi.get_parent().name if mi.get_parent() else "")
	return n.begins_with("carbin_") or n.begins_with("cockpit_") or n.to_lower().contains("wheel") or RegEx.create_from_string("draw\\d+_[a-z]+_[a-z0-9]+_\\d\\d").search(n) != null


var _tex_cache := {}


# A track texture's own compressed levels (<name>.bct beside its PNG, tools/fm3_tex.py bc_of, 2026-12-13), or null: no PNG to decode,
# no second compression, and the game's mips. Only with our engine (its BC1 keeps the one-bit alpha). FM3_BCT=0: off; =1: the
# textures but the lightmaps.
func _load_bct(png: String) -> Image:
	if _ev("FM3_BCT") == "0" or not ClassDB.class_exists("FM3Static") or (_ev("FM3_BCT") == "1" and png.get_file().begins_with("lmatlas")):
		return null
	var p := png.get_basename() + ".bct"
	if not FileAccess.file_exists(p):
		return null
	var b := FileAccess.get_file_as_bytes(p)
	if b.size() < 24 or b.slice(0, 4).get_string_from_ascii() != "BCT1":
		return null
	var fmt: int = {1: Image.FORMAT_DXT1, 3: Image.FORMAT_DXT3, 5: Image.FORMAT_DXT5, 4: Image.FORMAT_RGTC_R}[b.decode_u32(4)]  # (4: our engine reads it as grey)
	return Image.create_from_data(b.decode_u32(8), b.decode_u32(12), true, fmt, b.slice(20))


const ROAD_TEX := preload("res://viewer/fm3_road.gd")
var _road_tex = null
var _car_vel := {}  # car -> its velocity, the game's world


func _road_update() -> void:
	if _road_tex == null:
		return
	var v := Vector3.ZERO
	if _ev("FM3_ROADTEX_SPEED") != "":
		v = -_cam.global_transform.basis.z * float(_ev("FM3_ROADTEX_SPEED"))  # (the way the camera looks)
		v.z = -v.z
	elif _car_vel.has(_live_player) and Time.get_ticks_msec() - int(_car_seen.get(_live_player, 0)) < 200:
		v = _car_vel[_live_player]
	_road_tex.update(v)


func _load_tex(gltf_path: String, rel: String) -> Texture2D:
	var p := gltf_path.get_base_dir().path_join(rel)
	if not _tex_cache.has(p):
		var img: Image = null
		_lib_mutex.lock()
		var pre_ = _img_pre.get(p)
		_img_pre.erase(p)
		_lib_mutex.unlock()
		if pre_ is Image:
			_tex_cache[p] = ImageTexture.create_from_image(pre_)  # (decoded with mipmaps on the library worker)
			return _tex_cache[p]
		img = _load_bct(p)
		if gltf_path == _gltf_path and rel.get_file() == String((_track_json().get("RoadTex", {}) as Dictionary).get("png", "")) and _ev("FM3_ROADTEX") != "0":
			# (2026-12-14: the road's asphalt, the game's own live copy of it, fm3_road.gd)
			var ri_ := img if img != null else Image.load_from_file(p)
			var ro_ = ROAD_TEX.new()
			if ro_.setup(ri_, _track_json()["RoadTex"]):
				_road_tex = ro_
				_tex_cache[p] = ro_.texture
				print("world_view: the road's asphalt drawn live from ", rel.get_file())
				return _tex_cache[p]
		if img != null:
			_tex_cache[p] = ImageTexture.create_from_image(img)
			return _tex_cache[p]
		img = Image.load_from_file(p)
		if img == null:
			_tex_cache[p] = null
		else:
			img.generate_mipmaps()
			_tex_cache[p] = ImageTexture.create_from_image(img)
	elif not _img_pre.is_empty():
		_lib_mutex.lock()
		_img_pre.erase(p)
		_lib_mutex.unlock()
	return _tex_cache[p]


func _blend_material(m: BaseMaterial3D, f: Dictionary, gltf_path: String) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = GLASS_SHADER if String(f["mode"]) == "refl" else (BLEND_ALPHA_SHADER if String(f["mode"]) in ["opac2", "rdline2", "rdline3", "road1o"] \
			or (String(f["mode"]) == "refl2" and f.get("opacity") != null and float(f["opacity"]) < 0.999 and _ev("FM3_GLASS_OPAC") != "0") else BLEND_SHADER)
	var tex: Array = f["tex"]
	if String(f["mode"]) == "refl":
		sm.set_shader_parameter("has_diffuse", bool(f.get("has_diffuse", false)))
		sm.set_shader_parameter("gain", float(f.get("gain", f["tint1"][2])))
		sm.set_shader_parameter("glow", float(f.get("glow", 0.0)))
		# (blended only below opacity 1: at P[1].z = 1 the game's alpha is 1 whatever the texture's (Sebring's motorhomes,
		# the parked cars: in Godot's transparent pass they let cars behind them show through, live +1.8, 2026-12-02)
		if f.get("opacity") != null and float(f["opacity"]) < 0.999 and _ev("FM3_GLASS_OPAC") != "0":
			sm.shader = GLASS_OPAC_SHADER
			sm.set_shader_parameter("opacity", float(f["opacity"]))
		var cube := _env_cube(gltf_path, String(tex[0]).get_base_dir())
		sm.set_shader_parameter("has_env", cube != null)
		if cube != null:
			sm.set_shader_parameter("env_cube", cube)
			# (the static cube's x2 (envcube.json) tried on the glass, 2026-12-02: one boot per track, x2 against x1:
			# the GP 19.9 / 20.0 but MapleValley +1.5, Catalunya +0.4, Sebring +0.3: x1 stays; FM3_GLASS_CUBE_GAIN tests)
			sm.set_shader_parameter("cube_gain", float(_ev("FM3_GLASS_CUBE_GAIN")) if _ev("FM3_GLASS_CUBE_GAIN") != "" else 1.0)
		if _ev("FM3_ENV_FLIP") != "":
			var fl := _ev("FM3_ENV_FLIP").replace("_", ",").split_floats(",")
			sm.set_shader_parameter("env_flip", Vector3(fl[0], fl[1], fl[2]))
		sm.set_shader_parameter("debug_env_only", _ev("FM3_ENV_ONLY") != "")
		if _ev("FM3_GLASS_PART") != "":
			sm.set_shader_parameter("debug_part", int(_ev("FM3_GLASS_PART")))
		# (2026-12-04: the glass takes the sun's shadow near the cars only, as the baked track; =1: the raw shadow map)
		sm.set_shader_parameter("glass_shadow_raw", _ev("FM3_GLASS_SHADOW_RAW") == "1")
	_apply_track_light(sm, gltf_path)
	_blend_mats.append(sm)
	sm.set_shader_parameter("sun_dir", _sun_to)
	sm.set_shader_parameter("albedo_tex", _load_tex(gltf_path, tex[0]))
	sm.set_shader_parameter("road_gate_clamp", _ev("FM3_ROAD_GATE_CLAMP") != "0")
	sm.set_shader_parameter("road_skid_sat", _ev("FM3_SKID_SAT") != "0")
	if _ev("FM3_BLEND_DEBUG") != "":
		sm.set_shader_parameter("debug_out", int(_ev("FM3_BLEND_DEBUG")))
	if _ev("FM3_SPEC_MASK") != "":
		sm.set_shader_parameter("spec_mask_mode", int(_ev("FM3_SPEC_MASK")))
	if _ev("FM3_GRAIN_LUM") == "0":
		sm.set_shader_parameter("grain_lum", false)  # (the road grain's file rgb, not the game's grey copy)
	if _ev("FM3_SHLDR5_SWAP") == "1":
		sm.set_shader_parameter("shldr5_swap", true)
	sm.set_shader_parameter("tex1", _load_tex(gltf_path, tex[1]))
	if tex.size() > 2:
		sm.set_shader_parameter("tex2", _load_tex(gltf_path, tex[2]))
	if tex.size() > 3:
		sm.set_shader_parameter("tex3", _load_tex(gltf_path, tex[3]))
	if tex.size() > 4:
		sm.set_shader_parameter("tex4", _load_tex(gltf_path, tex[4]))
	if f.has("scale3"):
		sm.set_shader_parameter("scale3", Vector2(f["scale3"][0], f["scale3"][1]))
	if f.has("rot"):
		sm.set_shader_parameter("rot4", Vector4(f["rot"][0], f["rot"][1], f["rot"][2], f["rot"][3]))
	var mode_name := String(f["mode"])
	sm.set_shader_parameter("mode", {"blend": 1, "road": 2, "paint": 3, "edge": 4, "mix": 5, "curb": 6, "refl": 7, "ovly": 8, "blend3": 9, "road3": 10, "road2u": 11, "road2": 12, "opac2": 13, "rdline2": 14, "palette": 15, "dualmix": 16, "rdline3": 17, "road1": 18, "paint4": 19, "shldr5": 20, "mul2": 21, "road1o": 22, "edgeovly": 23, "rndm": 24, "vclr2uv": 25, "skid4": 26, "vclrmix": 27, "terr4": 28, "refl2": 29, "edgeroad": 30, "road3x": 31, "decal6": 32}.get(mode_name, 1))
	if f.has("scale2"):
		sm.set_shader_parameter("scale2", Vector2(f["scale2"][0], f["scale2"][1]))
	sm.set_shader_parameter("vclr", bool(f.get("vclr", false)))
	sm.set_shader_parameter("use_dlight", bool(f.get("dlight", false)) and _ev("FM3_DECAL_SHADE") != "0")
	sm.set_shader_parameter("scale0", Vector2(f["scale0"][0], f["scale0"][1]))
	sm.set_shader_parameter("scale1", Vector2(f["scale1"][0], f["scale1"][1]))
	sm.set_shader_parameter("tint0", Vector3(f["tint0"][0], f["tint0"][1], f["tint0"][2]))
	if mode_name == "palette":
		_highlight(sm, f.get("spec"))
	sm.set_shader_parameter("tint1", Vector3(f["tint1"][0], f["tint1"][1], f["tint1"][2]))
	if f.has("tint2"):
		sm.set_shader_parameter("tint2", Vector3(f["tint2"][0], f["tint2"][1], f["tint2"][2]))
	if f.has("chan"):
		sm.set_shader_parameter("paint_chan", float(f["chan"]))
	for k_ in ["add0", "add1"]:
		if f.has(k_):
			sm.set_shader_parameter(k_, Vector3(f[k_][0], f[k_][1], f[k_][2]))
	if f.has("relief") and tex.size() > 4:
		# the terrain's normal-map relief (blend mode 9; FM3_RELIEF_K=<k> overrides, 0 = off; FM3_RELIEF_FLIP=x,y signs)
		var rk := _ev("FM3_RELIEF_K")
		sm.set_shader_parameter("relief_k", float(rk) if rk != "" else float(f["relief"]))
		sm.set_shader_parameter("nrm_scale", float(f.get("nrm_scale", 1.0)))
		if _ev("FM3_RELIEF_FLIP") != "":
			var rf := _ev("FM3_RELIEF_FLIP").split_floats(",")
			sm.set_shader_parameter("relief_flip", Vector2(rf[0], rf[1]))
	if _ev("FM3_GRAIN_BIAS") != "":
		sm.set_shader_parameter("grain_bias", float(_ev("FM3_GRAIN_BIAS")))
	elif mode_name in ["road", "ovly"]:
		# (2026-12-01) no mip bias on the generic road recipe (road_blnd_diff_spec*: Fujimi's asphalt, undecoded) and
		# AmalfiGP's cobbles (ovly): the -1 that gives the decoded road recipes the game's grain made Fujimi's road
		# speckled: near-road detail (mean neighbour difference) the game 10.2, -1 32.4, 0 13.0 (offline, the live camera).
		# FM3_GRAIN_BIAS_GENERIC=<b>: this bias (tests; -1 = the old)
		var gbg := _ev("FM3_GRAIN_BIAS_GENERIC")
		sm.set_shader_parameter("grain_bias", float(gbg) if gbg != "" else (GRAIN_BIAS_GENERIC if mode_name == "road" else GRAIN_BIAS_OVLY))
	elif mode_name != "paint4":
		# (2026-12-02) the decoded recipes' grain bias: -0.5 under 16x (the shader's -1 was set before it). One boot each,
		# -1 / -0.5 / 0: the Nordschleife 15.0 / 15.0 / 14.9, Suzuka 13.5 / 13.4 / 13.3, the GP 15.7 / 15.5 / 15.4, CrownJewel
		# grid 13.4 / 13.3; sharpness over the tiles ours / game 1.13 / 1.11 / 1.07, 1.06 / 1.04 / 1.02, 1.05 / 1.00 / 0.95
		# (0 softer than the game on the GP: the score rewards blur). FM3_GRAIN_BIAS_DECODED=<b> tests
		var gbd := _ev("FM3_GRAIN_BIAS_DECODED")
		sm.set_shader_parameter("grain_bias", float(gbd) if gbd != "" else GRAIN_BIAS_DECODED)
	if f.get("bias") is Array and _ev("FM3_TEX_BIAS") == "":
		# (2026-12-14: the game's mip bias of each texture, tools/fm3_bias.py, packed: draw_frag.glsl fm3_bi)
		var pk_ := 0
		for k_ in mini((f["bias"] as Array).size(), 4):
			pk_ |= clampi(int(round(-32.0 * float(f["bias"][k_]))), 0, 63) << (6 * k_)
		sm.set_shader_parameter("tex_bias", float(pk_))
		sm.set_shader_parameter("grain_bias", 0.0)
	elif mode_name == "blend3" and _ev("FM3_TEX_BIAS") == "":
		# (2026-12-01) the terrain's layers at the game's sharper mips: its fetches carry -1.1875 (AmalfiGP capture); with
		# 16x, -1 there: the cliff's detail 22.3 / 27.2 / 24.8 -> 29.2 / 32.4 / 30.9 at -1.1875, the game's 26.9 / 30.4 / 29.5
		sm.set_shader_parameter("tex_bias", BLEND3_TEX_BIAS)
	if mode_name in ["road", "paint", "edge"]:
		var g := _load_tex(gltf_path, tex[0])
		if g != null:
			var gi := g.get_image() if not (g is Texture2DRD) else null
			if gi != null and gi.is_compressed():
				gi.decompress()  # (2026-12-13: the game's own blocks, _load_bct: get_pixel reads black from them: CrownJewel's road white)
			var sum := 19.2  # (the live asphalt, fm3_road.gd: no picture to read back; 0.3)
			if gi != null:
				sum = 0.0
				gi.resize(8, 8)
				for y in 8:
					for x in 8:
						var c := gi.get_pixel(x, y)
						sum += (c.r + c.g + c.b) / 3.0
			sm.set_shader_parameter("grain_mean", sum / 64.0)
	sm.set_shader_parameter("has_lightmap", m.ao_enabled and m.ao_texture != null)
	if m.ao_texture != null:
		sm.set_shader_parameter("light_tex", m.ao_texture)
	if mode_name == "refl":
		var hl = m.get_meta("extras").get("fm3_hl") if m.has_meta("extras") and m.get_meta("extras") is Dictionary else null
		if hl is Dictionary and not (_ev("FM3_HIGHLIGHT") in ["0", "1"]):
			sm.set_shader_parameter("hl", Vector4(hl["k"], hl["p"], hl["p1"], hl.get("k0", 0.0)))
	else:
		_highlight2(sm, m, gltf_path)
	return sm


func _fly_step(delta: float) -> void:
	if Input.is_key_pressed(KEY_ESCAPE):
		quit(0)
		return
	var looking := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if looking else Input.MOUSE_MODE_VISIBLE
	if looking:
		var mv := Input.get_last_mouse_velocity() * delta
		_yaw -= mv.x * 0.003
		_pitch = clamp(_pitch - mv.y * 0.003, -1.5, 1.5)
	var basis := Basis(Vector3.UP, _yaw) * Basis(Vector3.RIGHT, _pitch)
	var dir := Vector3.ZERO
	if Input.is_key_pressed(KEY_W): dir += -basis.z
	if Input.is_key_pressed(KEY_S): dir += basis.z
	if Input.is_key_pressed(KEY_A): dir += -basis.x
	if Input.is_key_pressed(KEY_D): dir += basis.x
	if Input.is_key_pressed(KEY_E): dir += Vector3.UP
	if Input.is_key_pressed(KEY_Q): dir += Vector3.DOWN
	var speed := 12.0
	if Input.is_key_pressed(KEY_SHIFT): speed = 60.0
	if Input.is_key_pressed(KEY_CTRL): speed = 2.0
	_fly_xf = Transform3D(basis, _fly_xf.origin + dir.normalized() * speed * delta if dir != Vector3.ZERO else _fly_xf.origin)
	_cam.global_transform = _fly_xf  # (also with triple screens: the sky dome follows it)
	if not _screens.is_empty():
		for scr in _screens:
			var c: Camera3D = scr["camera"]
			c.global_transform = TripleCameras.screen_transform(_fly_xf, float(scr.get("rot_y", 0.0)))


# The game camera (one FM3_LIVE datagram) as a Godot camera transform in the glTF's world.
static func live_transform(b: PackedByteArray, axes: PackedFloat32Array) -> Transform3D:
	var v := PackedFloat32Array()
	v.resize(16)
	for k in 16:
		v[k] = b.decode_float(16 + 4 * k)
	# p_cam = p_world * V (row vectors): the 3x3's columns are the camera's axes in the world, row 3 = -(c . axis).
	var right := Vector3(v[0], v[4], v[8])
	var up := Vector3(v[1], v[5], v[9])
	var fwd := Vector3(v[2], v[6], v[10])
	var c := -(right * v[12] + up * v[13] + fwd * v[14])
	var s := Vector3(axes[0], axes[1], axes[2])
	var x := s * right * axes[3]
	var y := s * up * axes[4]
	var z := -(s * fwd)
	return Transform3D(Basis(x, y, z).orthonormalized(), s * c)


# A car body's world matrix (one FM3K datagram) in the glTF's world: rows = the car's axes, row 3 = its position, each
# mirrored like the camera (a mirrored basis: only products A(t) * A(0)^-1 are used, where the mirror cancels).
static func car_transform(b: PackedByteArray, axes: PackedFloat32Array) -> Transform3D:
	var s := Vector3(axes[0], axes[1], axes[2])
	var r := []
	for row in 4:
		r.append(Vector3(b.decode_float(16 + 16 * row), b.decode_float(20 + 16 * row), b.decode_float(24 + 16 * row)) * s)
	return Transform3D(Basis(r[0], r[1], r[2]), r[3])


static func _is_blur_wheel(mi: Node) -> bool:
	var n := (String(mi.name) + " " + String(mi.get_parent().name if mi.get_parent() else "")).to_lower()
	return n.contains("wheel") and n.contains("blur")


# A wheel mesh's part in the speed blur: 1 the blurred rim / lip (fades in), 0 the sharp rim / lip it replaces (fades out),
# 2 the rest (tyre, inner barrel, hub: always drawn, as in the game).
static func _wheel_blur_kind(mi: Node) -> int:
	if _is_blur_wheel(mi):
		return 1
	var n := String(mi.name).to_lower()
	if n.contains("tire") or n.contains("tread") or n.contains("sidewall") or n.contains("inner_rim") or n.contains("wheel_black"):
		return 2
	return 0


# Wheel k of an FM3W datagram (its world matrix as drawn) in the glTF's world, mirrored like car_transform.
static func wheel_transform(b: PackedByteArray, k: int, axes: PackedFloat32Array) -> Transform3D:
	var s := Vector3(axes[0], axes[1], axes[2])
	var o := 16 + 64 * k
	var r := []
	for row in 4:
		r.append(Vector3(b.decode_float(o + 16 * row), b.decode_float(o + 16 * row + 4), b.decode_float(o + 16 * row + 8)) * s)
	return Transform3D(Basis(r[0], r[1], r[2]), r[3])


# A cockpit gauge needle's turn at grid placement (glTF space): the needle's parameter (0 = its _min part, 1 = _max)
# from the game's value through carattribs.xml's TickMarks (linear between them, extended past the ends), then the
# angle (min -> mid for 0..0.5, mid -> max for 0.5..1, fm3_track_export.py needle_turn). Speed: the car's own speed
# (m/s, from its streamed matrices); tach: the player's engine speed ("FM3E"; idle until one comes); fuel: full.
var _steer_log_ms := 0


var _needle_log := _ev("FM3_NEEDLE_LOG") == "1"


func needle_turn(n: Dictionary, car) -> Transform3D:
	var gauge := String(n.get("gauge", ""))
	if gauge == "steering":
		# turning right = clockwise seen from the driver = negative about the axis (which points at the driver)
		var deg := 0.0
		if car != _live_player and _car_steer.has(car) and _ev("FM3_AI_STEER") != "0":
			# (another car: its own steering from its physics object, not the player's stick)
			deg = float(_car_steer[car]) * float(n.get("game_deg", STEER_GAME_DEG)) * (-1.0 if _ev("FM3_AI_STEER_FLIP") == "1" else 1.0)
		elif car != _live_player and _live_player != 0:
			deg = 0.0  # (another car without its own steering: not the player's stick)
		elif _steer_mode == "input":
			deg = _steer * 0.5 * (_steer_lock if _steer_lock > 0.0 else _wheel_lock_arg)
		elif _steer_mode == "game":
			deg = _steer * float(n.get("game_deg", STEER_GAME_DEG))
		if _ev("FM3_STEER_LOG") == "1" and car == _live_player and Time.get_ticks_msec() - _steer_log_ms > 1000:
			_steer_log_ms = Time.get_ticks_msec()
			print("world_view: steering: the player's stick %.3f, its physics object %.3f" % [_steer, float(_car_steer.get(car, 0.0))])
		var ax: Array = n["axis"]
		var pv0: Array = n["pivot"]
		var sb := Basis(Vector3(ax[0], ax[1], ax[2]).normalized(), -deg_to_rad(deg))
		var sp := Vector3(pv0[0], pv0[1], pv0[2])
		return Transform3D(sb, sp - sb * sp)
	var param := 0.0
	var ticks: Array = n.get("ticks", [])
	var value := 0.0
	if gauge == "fuel":
		param = needle_param(ticks, _gauge_fuel, 0.0, 1.0)
	elif gauge == "boost":
		value = _gauge_boost
		param = needle_param(ticks, value, -14.7, _gauge_boost_max)
	else:
		# (the player's speed as streamed: its instruments' own value; other cars from their motion)
		value = (_player_speed if car == _live_player and _player_speed > 0.0 else float(_car_speed.get(car, 0.0))) if gauge == "speed" \
				else (_engine_rpm if _engine_rpm >= 0.0 else NEEDLE_IDLE_RPM)
		param = needle_param(ticks, value, 0.0, _gauge_top if gauge == "speed" else (_engine_redline if _engine_redline > 0.0 else 8000.0))
		if _needle_log and car == _live_player and _frames % 200 == 0:
			print("gauges: top %.1f m/s, redline %.0f, fuel %.2f, boost %.1f of %.1f" % [_gauge_top, _engine_redline, _gauge_fuel, _gauge_boost, _gauge_boost_max])
			print("needle %s: value %.2f (rpm %.0f, speed %.2f) param %.3f" % [gauge, value, _engine_rpm, float(_car_speed.get(car, 0.0)), param])
	param = clampf(param, 0.0, 1.0)
	if n.has("slide_max"):
		# (a sliding pointer, fm3_track_export.needle_slide: the Datsun 510's fuel gauge)
		var sm_: Array = n["slide_mid"]
		var sx_: Array = n["slide_max"]
		var vm_ := Vector3(sm_[0], sm_[1], sm_[2])
		var vx_ := Vector3(sx_[0], sx_[1], sx_[2])
		return Transform3D(Basis.IDENTITY, vm_ * (param / 0.5) if param <= 0.5 else vm_ + (vx_ - vm_) * ((param - 0.5) / 0.5))
	var mid := float(n["mid"])
	var angle := param / 0.5 * mid if param <= 0.5 else mid + (param - 0.5) / 0.5 * (float(n["max"]) - mid)
	var a: Array = n["axis"]
	var pv: Array = n["pivot"]
	var b := Basis(Vector3(a[0], a[1], a[2]).normalized(), angle)
	var p := Vector3(pv[0], pv[1], pv[2])
	return Transform3D(b, p - b * p)


const NEEDLE_IDLE_RPM := 900.0
const RIM_SCALE := 0.5  # wheel rims' colour (the game lights them by its ambient at PaintScale 0.75; see the material loop)
const RIM_REFLECTION := 0.25  # painted rims' environment reflection (body paint 1.0 / 1.6)
const RIM_SPECULAR := 0.1  # ... and their reflection (Godot's default 0.5: light grey rims where the game's are dark)
const CHROME_SCALE := 0.25  # car chrome's reflection level (see the material loop)
# FM3's own cockpit wheel at full steering input: carattribs.xml SteeringWheelAngleOverride in turns (the export's
# game_deg; the CR-X's 0.206 = 74 deg matches its in-car pictures, ~73); cars without one (0) take the game's default,
# not measured yet: this guess.
const STEER_GAME_DEG := 90.0


# The game's own rule (2026-12-13, code at 8258EAC0): between the tick marks round the value, where (0, lowest) comes before the first
# and (1, highest) after the last; without ticks (129 of the 436 cars) straight from the lowest to the highest. Until then those cars'
# speedometer and tacho stood at 0, and past the last tick its slope went on.
func needle_param(ticks: Array, value: float, lowest := 0.0, highest := 0.0) -> float:
	var p0 := 0.0
	var v0 := lowest
	var p1 := 1.0
	var v1 := highest
	for t in ticks:
		if value < float(t[1]):
			p1 = float(t[0])
			v1 = float(t[1])
			break
		p0 = float(t[0])
		v0 = float(t[1])
	if v1 - v0 <= 1e-6:
		return p0
	return p0 + (p1 - p0) * clampf((value - v0) / (v1 - v0), 0.0, 1.0)


# Brake and reverse lights per car (see _car_accel): the player's brake from its input, the others' from deceleration,
# held 0.25 s so they do not flicker; reverse while moving backwards.
# The player's engine sound (2026-11-25, fm3_engine_audio.gd): the game's own loops and tuning for the car FM3N names,
# from out/audio/<car>/engine.json (tools/fm3_engine_audio.py <car>), driven by the stream's rpm ("FM3E"). Throttle is
# the car's throttle ("FM3E" v4; estimated from the rpm's rise from older streams). FM3_NO_ENGINE_AUDIO=1: off.
var _engine_audio: Node3D = null
var _engine_audio_car := ""
var _engine_rpm_prev := -1.0
var _engine_throttle := 0.0
var _engine_t_prev := 0
var _player_throttle := -1.0  # the car's throttle 0..1 ("FM3E" v4; -1 = not in the stream)
var _player_gear := -1
var _player_speed := -1.0  # m/s from FM3E v5 (-1 = not sent)
var _player_wheel_speed := [0.0, 0.0, 0.0, 0.0]  # FL FR RR RL
var _player_tyre_temp := [0.0, 0.0, 0.0, 0.0]  # deg C, FL FR RR RL (FM3E v6)
var _player_suspension := [0.0, 0.0, 0.0, 0.0]  # m, FL FR RR RL (FM3E v7)
var _player_acc := Vector3.ZERO  # m/s2, car frame: x right, y up, z forward (FM3E v8)
var _player_acc_ok := false


func _update_engine_audio(player, moves: Dictionary) -> void:
	if _ev("FM3_NO_ENGINE_AUDIO") != "" or player == null or int(player) < 0 or not _car_names.has(player):
		return
	var nm := String(_car_names[player]["name"])
	if nm != _engine_audio_car:
		_engine_audio_car = nm
		if _engine_audio != null:
			_engine_audio.queue_free()
			_engine_audio = null
		var dir := ProjectSettings.globalize_path("res://").path_join("../out/audio")
		var path := ""
		var d := DirAccess.open(dir)
		if d != null:
			for f in d.get_directories():
				if f.to_lower() == nm.to_lower():
					path = dir.path_join(f).path_join("engine.json")
		var e := load("res://viewer/fm3_engine_audio.gd").new() as Node3D
		root.add_child(e)
		if path != "" and e.call("load_recipe", path):
			_engine_audio = e
			print("world_view: engine sound for %s (%s)" % [nm, path])
		else:
			e.queue_free()
			print("world_view: no engine sound for %s (tools/fm3_engine_audio.py %s)" % [nm, nm])
	if _engine_audio == null or not moves.has(player):
		return
	_engine_audio.global_transform = moves[player] as Transform3D
	if _engine_rpm > 0.0:
		var now_us := Time.get_ticks_usec()
		var dt := 0.016 if _engine_t_prev == 0 else clampf((now_us - _engine_t_prev) / 1e6, 1e-3, 0.25)
		_engine_t_prev = now_us
		var rise := 0.0 if _engine_rpm_prev < 0.0 else (_engine_rpm - _engine_rpm_prev) / dt
		_engine_rpm_prev = _engine_rpm
		var want := clampf(rise / 2500.0 + 0.3, 0.0, 1.0) * (1.0 - maxf(_player_brake, 0.0))
		if _player_throttle >= 0.0:
			want = _player_throttle  # (the car's own throttle, "FM3E" v4)
		_engine_throttle = lerpf(_engine_throttle, want, 1.0 - exp(-dt * 6.0))
		_engine_audio.set("rpm", _engine_rpm)
		_engine_audio.set("throttle", _engine_throttle)


var _lights_set := {}  # car -> Vector2(brake shown, reversing) last applied
var _flare_sun_set := Vector3.INF  # (the sun glow's sun_dir last set)
var _today_on := true  # (FM3_TODAY_TOGGLE)
var _ft_samples := PackedFloat32Array()  # (the fps log's frame times)
var _ft_last_us := 0
var _ft_drawn0 := 0
var _cshadow_old := false  # (FM3_CSHADOW_TOGGLE: the car-shadow loop for every pixel, as before)


func _update_lights(player) -> void:
	for car in _light_mats:
		# The game's brake lights are on or off (its own shots, 2026-11-27: the CR-X's lamps fully lit at a 7% brake,
		# dark the frame before at 0), with no fade either way: each car's brake from its physics object ("FM3B"), else
		# the player's own ("FM3E"), else (an older stream) a guess from the car's deceleration. Until 2026-11-27 the
		# player's lamps followed the pedal (gradual) and faded over 0.25 s, and the AI cars' lit when they only lifted.
		var on := 0.0
		if _car_brake.has(car) and Time.get_ticks_msec() - int(_car_brake[car][1]) < 500:
			on = 1.0 if float(_car_brake[car][0]) > 0.01 else 0.0
		elif car == player and _player_brake >= 0.0:
			on = 1.0 if _player_brake > 0.01 else 0.0
		elif float(_car_accel.get(car, 0.0)) < -BRAKE_DECEL and float(_car_speed.get(car, 0.0)) > 1.5:
			on = 1.0
		if _ev("FM3_BRAKE_TEST") == "1":
			on = 1.0  # (tests: every car's brake lights on)
		var shown := on
		_car_lit[car] = shown
		var back := bool(_car_back.get(car, false))
		# (2026-12-07: set only when it changes: a material parameter set marks the material for a uniform upload each time,
		# ~50 lamp materials a frame before)
		var lkey := Vector2(shown, 1.0 if back else 0.0)
		if _lights_set.get(car) == lkey:
			continue
		_lights_set[car] = lkey
		for e in _light_mats[car]:
			if e[1] == "lens":
				# (2026-12-16: the lens no longer glows with the brake: the game lights the bulbs alone, which shine through the dark lens
				# (New York, frozen with the brakes on); the whole lens flooded red. FM3_LENS_GLOW=1: as before)
				var lg_ := shown if _ev("FM3_LENS_GLOW") == "1" else 0.0
				(e[0] as ShaderMaterial).set_shader_parameter("glow", lg_)
				if (e[0] as ShaderMaterial).next_pass is ShaderMaterial:
					((e[0] as ShaderMaterial).next_pass as ShaderMaterial).set_shader_parameter("glow", lg_)
				continue
			if String(e[1]).ends_with("_lamp"):
				(e[0] as ShaderMaterial).set_shader_parameter("glow", shown * _brake_energy() if e[1] == "brake_lamp" else (1.5 if back else 0.0))
				continue
			var lm := e[0] as BaseMaterial3D
			if e[1] == "brake":
				lm.emission_energy_multiplier = shown * _brake_energy()
				# (the lamp's whitish texture tinted red while lit: the game's lit lamp is saturated red, not pink)
				lm.albedo_color = Color(1.0, 1.0 - 0.85 * shown, 1.0 - 0.85 * shown)
			else:
				lm.emission_energy_multiplier = 1.5 if back else 0.0


# The wheels' spin in stage B (2026-11-27, user: "the cars' wheels not turning at all"): the game puts a wheel's spin
# into its matrix (car +0x190, "FM3W") when it draws the car, which stage B skips: the streamed wheels kept their
# steering and suspension but stood still (0-0.6 degrees a viewer frame at 35 m/s, where a 31 cm wheel turns ~30). Each
# wheel turns here about its axle (the car's up crossed with its direction of travel, so no axis convention is assumed;
# backwards too) by the distance the car moved over the wheel's radius, accumulated per wheel. FM3_WHEEL_SPIN=0: off.
# Crash damage (2026-11-27; LIVE.md "Crash damage"). The game moves each car vertex along its own damage direction by
# the car's damage lattice: 10 x 10 x 10 cells fitted to the car (origin vc41, inverse extent vc42), each cell 8 corner
# amounts blended trilinearly, the sum clamped to 0..1 and to vc58 (the paint vertex shader a102319a5aef757b).
# FM3-ReGPU live_camera.cpp streams each car's table ("FM3D", 4 packets of 8,000 bytes, big-endian floats, sent when it
# changes and every 2 s); the library's <car>_damage.bin holds the body meshes' directions (fm3_car_library.py). On a
# change the car's body meshes get new vertex positions (CPU, at most twice a second a car). FM3_DAMAGE=0 off.
var _dmg_raw := {}  # car -> PackedByteArray(32000): the table as received
var _dmg_lat := {}  # car -> [origin Vector3, inverse extent Vector3, clamp lo, clamp hi]
var _dmg_chunks := {}  # car -> bit mask of the chunks received
var _dmg_dirty := {}  # car -> true: a new table to apply
var _dmg_applied := {}  # car -> msec of the last deformation
var _dmg_count := {}  # car -> FM3D packets received (FM3_DAMAGE_LOG=1 prints them every 5 s)
var _dmg_log_at := 0
var _dmg_job := {}  # the deformation in progress (car, table, next part)
var _dmg_pre := {}  # car -> [lattice key, per part: vertex index, cell, place in the cell, direction]
var _dmg_moved := {}  # car -> true: its meshes were rebuilt once (a later all-zero table puts them back)
var _dmg_parts := {}  # car -> [[MeshInstance3D, original vertices, directions], ...]
var _dmg_pending := {}  # car -> [its scene, <car>_damage.bin]: not loaded until the car is damaged
var _dmg_zero := PackedByteArray()  # (32,000 zero bytes: an undamaged table)


# The car's damage directions and parts, loaded the first time they are needed (a damaged table or a parts report for a
# damaged car): at attach they cost ~0.27 s a car, for cars that mostly never crash.
# (2026-12-20) Every car's damage data made ready before the start (on the grid, in the pre-race menu), one car every few
# frames: at its first contact it was a 10-45 ms frame in the race (parse and the parts' vertices, then the texture).
# FM3_DMG_AHEAD=0: at the first contact, as before.
func _damage_ahead() -> void:
	if not _dmg_on or _frames % 2 != 1 or _lib_attaching or _ev("FM3_DMG_AHEAD") == "0" or _race_running():
		return
	if _frames % 12 == 5:
		for car in _dmg_match:
			_damage_ensure(car)
			return
		for car in _dmg_pending:
			_damage_ensure(car)
			return
	if not _dmg_job.is_empty():
		return
	# each part's place in the damage lattice, one part at a time (the job did them at the first contact, ~20 ms a car)
	for car in _dmg_parts:
		if not _dmg_lat.has(car) or _dmg_ahead_done.has(car):
			continue
		var lat: Array = _dmg_lat[car]
		var key := str([lat[0], lat[1]])
		if not _dmg_pre.has(car) or String(_dmg_pre[car][0]) != key:
			_dmg_pre[car] = [key, []]
		var pre_all: Array = _dmg_pre[car][1]
		var parts: Array = _dmg_parts[car]
		pre_all.resize(maxi(pre_all.size(), parts.size()))
		for i in parts.size():
			if pre_all[i] != null or not is_instance_valid(parts[i][0]):
				continue
			var mi := parts[i][0] as MeshInstance3D
			var am = mi.get_meta("fm3_bmerge_mesh") if mi.has_meta("fm3_bmerge_mesh") else mi.mesh
			if not (am is ArrayMesh):
				continue
			pre_all[i] = _damage_prepare(car, parts[i])
			pre_all[i].append_array([_surface_arrays(am, 0).duplicate(), am.surface_get_material(0), am.surface_get_primitive_type(0)])
			return
		_dmg_ahead_done[car] = true
		print("world_view: car %08X damage: its %d parts made ready before the start" % [car, parts.size()])
		return
	if _spark_pool.is_empty() and not _dmg_parts.is_empty() and _ev("FM3_SPARKS") != "0":
		for i in 8:
			_spark_burst(Vector3(0, -2000, 0), Vector3.UP, 0.3)  # (the sparks' material and emitters, out of sight)
		return
	# (one emitter of the tyres' smoke, dust, grass and dirt, out of sight: the first of each in the race was a 10 ms frame)
	if not _fx_warm and _ev("FM3_FX") != "0" and _fx_setup():
		_fx_warm = true
		for pm in [[_fx_proc, _fx_quad]] + _fx_loose.values():
			var e := GPUParticles3D.new()
			e.amount = 4
			e.one_shot = true
			e.process_material = pm[0]
			e.draw_pass_1 = pm[1]
			e.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			e.position = Vector3(0, -2000, 0)
			root.add_child(e)
			e.emitting = true


var _dmg_ahead_done := {}
var _fx_warm := false


func _damage_ensure(car) -> bool:
	if _dmg_parts.has(car):
		return true
	if _dmg_match.has(car):
		var st_: Dictionary = _dmg_match[car]
		if not WorkerThreadPool.is_task_completed(int(st_["task"])):
			return false
		WorkerThreadPool.wait_for_task_completion(int(st_["task"]))
		_dmg_match.erase(car)
		var tf_ := Time.get_ticks_usec()
		_damage_parts_finish(st_)
		print("world_view: car %08X damage data applied (%d ms; matched on a worker in %d ms)" % [car, (Time.get_ticks_usec() - tf_) / 1000, int(st_["tmt"]) / 1000])
		return _dmg_parts.has(car)
	if not _dmg_pending.has(car):
		return false
	if _dmg_load_frame == _frames and _ev("FM3_DMG_ONE_A_FRAME") != "0":
		return false  # (2026-12-08: one car's load a frame, ~20 ms; three cars hit together made an 83 ms frame)
	_dmg_load_frame = _frames
	var pe: Array = _dmg_pending[car]
	_dmg_pending.erase(car)
	if not is_instance_valid(pe[0]):
		return false
	_body_merge_free(car)  # (the damage data reads the parts' meshes)
	_bmerge_dmg_ms[car] = Time.get_ticks_msec()
	_bmerge_recheck_ms = Time.get_ticks_msec() + 4100
	var t0 := Time.get_ticks_usec()
	var job_: Dictionary = _dmg_fetch.get(car, {})
	_dmg_fetch.erase(car)
	if not job_.is_empty():
		WorkerThreadPool.wait_for_task_completion(int(job_["task"]))  # (long done: it started at the car's attach)
	_damage_parts_load(car, pe[0], String(pe[1]), job_)
	print("world_view: car %08X damage data %s (%d ms%s)" % [car, "collected, its match on a worker" if _dmg_match.has(car) else "loaded",
		(Time.get_ticks_usec() - t0) / 1000, ", prefetched" if not job_.is_empty() else ""])
	return _dmg_parts.has(car)


# (2026-12-08) A car's damage file and its damage texture (decoded, with mipmaps) read on a worker at the car's attach:
# at its first contact the load took ~120 ms on the main thread (~50 of it the texture), a stall per car in a race.
var _dmg_fetch := {}  # car -> {task, f: the file's bytes, img: the damage texture's image}
var _dmg_load_frame := -1  # (the frame of the last load: one a frame)
var _dmg_match := {}  # car -> its damage data's match running on a worker (_damage_parts_load / _damage_parts_finish)


func _damage_prefetch(car, path: String) -> void:
	if not _dmg_on or _dmg_fetch.has(car) or _ev("FM3_DMG_PREFETCH") == "0":
		return
	var job := {"path": path}
	job["task"] = WorkerThreadPool.add_task(_damage_fetch_task.bind(job), false, "fm3 damage data")
	_dmg_fetch[car] = job


static func _damage_fetch_task(job: Dictionary) -> void:
	var path: String = job["path"]
	if FileAccess.file_exists(path):
		job["f"] = FileAccess.get_file_as_bytes(path)
	var dpath := path.get_basename().trim_suffix("_damage") + "_tex/damage_lod0.png"
	if FileAccess.file_exists(dpath):
		var img := Image.load_from_file(dpath)
		if img != null:
			img.generate_mipmaps()
			job["img"] = img


func _damage_any(car) -> bool:
	if _dmg_zero.size() != 32000:
		_dmg_zero.resize(32000)
	return _dmg_raw.has(car) and (_dmg_raw[car] as PackedByteArray) != _dmg_zero
var _dmg_on := _ev("FM3_DAMAGE") != "0"


func _damage_packet(b: PackedByteArray) -> void:
	if not _dmg_on:
		return
	var car := int(b.decode_u32(8))
	var chunk := int(b.decode_u32(12))
	if chunk > 3:
		return
	_dmg_count[car] = int(_dmg_count.get(car, 0)) + 1
	if not _dmg_raw.has(car):
		var z := PackedByteArray()
		z.resize(32000)
		_dmg_raw[car] = z
		_dmg_chunks[car] = 0
	var raw: PackedByteArray = _dmg_raw[car]
	var data := b.slice(80, 8080)
	_dmg_lat[car] = [Vector3(b.decode_float(16), b.decode_float(20), b.decode_float(24)),
		Vector3(b.decode_float(32), b.decode_float(36), b.decode_float(40)), b.decode_float(64), b.decode_float(68)]
	var had := int(_dmg_chunks[car])
	if raw.slice(chunk * 8000, chunk * 8000 + 8000) != data or (had & (1 << chunk)) == 0:
		# (2026-12-08: spliced in natively, not 8000 GDScript byte writes)
		raw = raw.slice(0, chunk * 8000) + data + raw.slice(chunk * 8000 + 8000)
		_dmg_raw[car] = raw
		_dmg_chunks[car] = had | (1 << chunk)
		if int(_dmg_chunks[car]) == 15:
			_dmg_dirty[car] = true
			_spark_changed[car] = true
	# (sparks from every new table as it arrives, up to 4 a second: a scrape along a wall grinds the damage up a little
	# at a time; 2026-11-28, before only at the deformation, twice a second at most)
	if chunk == 3 and _spark_changed.has(car) and int(_dmg_chunks[car]) == 15:
		if _damage_ensure(car):
			_spark_changed.erase(car)
			_sparks_from_damage(car, _be_floats(raw))
		elif not _dmg_pending.has(car) and not _dmg_match.has(car):
			_spark_changed.erase(car)  # (no damage data; otherwise loaded a frame later, the next table's sparks)


func _damage_parts_load(car, scene_: Node, path: String, job: Dictionary = {}) -> void:
	if not _dmg_on or not FileAccess.file_exists(path):
		return
	var tq_ := [Time.get_ticks_usec()]
	var f: PackedByteArray = job["f"] if job.has("f") else FileAccess.get_file_as_bytes(path)
	if f.size() < 12 or f.slice(0, 4).get_string_from_ascii() != "FM3d":
		return
	var ver := int(f.decode_u32(4))
	if ver != 2 and ver != 3:
		return
	# (Godot's glTF import drops a mesh's unused vertices: the directions are matched by position, per part)
	# (2026-12-08: matched in C++ with our build, FM3Live.damage_match: the GDScript dictionaries took ~150 ms a car, a
	# stall at a car's first contact)
	var nat_ = _fm3_live()
	if nat_ != null and not nat_.has_method("damage_match_all"):
		nat_ = null
	var by_mesh := {}  # glTF mesh index -> {position: direction} of its part (natively: its index in nsrc_)
	var nsrc_ := []  # (natively: [positions, directions] per part group)
	var nparts_ := []  # (natively: [MeshInstance3D, vertices] matched in one call)
	var npsrc_ := []
	var nverts_ := []
	var groups_ := []  # [vertices, [glTF mesh index, ...]] per part (FM3P: which parts are still on the car)
	var o := 12
	for _g in int(f.decode_u32(8)):
		var nm := int(f.decode_u32(o))
		var ms := []
		for k in nm:
			ms.append(int(f.decode_u32(o + 4 + 4 * k)))
		o += 4 + 4 * nm
		var nv := int(f.decode_u32(o))
		o += 4
		var psz := PackedInt32Array([nv * 40])
		if ver >= 3:
			# (every buffer size the part is drawn with: LOD 0, the main file's LOD 1-5)
			var nsz := int(f.decode_u32(o))
			o += 4
			psz = PackedInt32Array()
			for q in nsz:
				psz.append(int(f.decode_u32(o + 4 * q)))
			o += 4 * nsz
		var pos := f.slice(o, o + 12 * nv).to_float32_array()
		var dir := f.slice(o + 12 * nv, o + 24 * nv).to_float32_array()
		o += 24 * nv
		if nat_ != null:
			for mi_ in ms:
				by_mesh[mi_] = nsrc_.size()  # (matched natively below: the source's index)
			nsrc_.append([pos, dir])
		else:
			var lut := {}
			for i in nv:
				lut[_dmg_key(Vector3(pos[3 * i], pos[3 * i + 1], pos[3 * i + 2]))] = Vector3(dir[3 * i], dir[3 * i + 1], dir[3 * i + 2])
			for mi_ in ms:
				by_mesh[mi_] = lut
		groups_.append([psz, ms])
	var parts := []
	var missed := 0
	var total := 0
	tq_.append(Time.get_ticks_usec())
	var tsa_ := 0
	var tmt_ := 0
	for mi in scene_.find_children("carbin_*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		var nm_ := String(m.name)
		var idx := int(nm_.get_slice("_", nm_.get_slice_count("_") - 1))
		if m.mesh == null or m.mesh.get_surface_count() != 1:
			continue
		if nat_ != null:
			var srcs_ := PackedInt32Array()
			if m.has_meta("dmg_src"):
				for si in (m.get_meta("dmg_src") as PackedInt32Array):
					if by_mesh.has(si):
						srcs_.append(int(by_mesh[si]))
			elif by_mesh.has(idx):
				srcs_.append(int(by_mesh[idx]))
			if srcs_.is_empty():
				continue
			var t1_ := Time.get_ticks_usec()
			var vv_: PackedVector3Array = _surface_arrays(m.mesh, 0)[Mesh.ARRAY_VERTEX]
			tsa_ += Time.get_ticks_usec() - t1_
			nparts_.append(m)
			npsrc_.append(srcs_)
			nverts_.append(vv_)
			continue
		var lut := {}
		if m.has_meta("dmg_src"):
			# (a merged body mesh, _merge_car_body: its parts' directions together)
			for si in (m.get_meta("dmg_src") as PackedInt32Array):
				if by_mesh.has(si):
					lut.merge(by_mesh[si])
		elif by_mesh.has(idx):
			lut = by_mesh[idx]
		if lut.is_empty():
			continue
		var verts: PackedVector3Array = _surface_arrays(m.mesh, 0)[Mesh.ARRAY_VERTEX]
		var dirs := PackedFloat32Array()
		dirs.resize(3 * verts.size())
		for i in verts.size():
			var kk := _dmg_key(verts[i])
			var d = lut.get(kk)
			if d == null:
				# (Godot keeps imported positions 16-bit within the mesh's box: up to ~0.1 mm off, maybe over a step)
				for dz in [-1, 0, 1]:
					for dy in [-1, 0, 1]:
						for dx in [-1, 0, 1]:
							if d == null:
								d = lut.get(kk + Vector3i(dx, dy, dz))
			if d == null:
				missed += 1
				continue
			dirs[3 * i] = d.x
			dirs[3 * i + 1] = d.y
			dirs[3 * i + 2] = d.z
		total += verts.size()
		parts.append([m, verts, dirs])
	var st_ := {"car": car, "parts": parts, "groups": groups_, "path": path, "job": job, "missed": missed, "total": total,
		"tq": tq_, "tsa": tsa_, "tmt": tmt_, "nsrc": nsrc_, "npsrc": npsrc_, "nverts": nverts_, "nparts": nparts_, "nat": nat_}
	if nat_ != null and not nparts_.is_empty():
		# (2026-12-08: the match on a worker (FM3_DMG_ASYNC=0: here): its ~12-17 ms were most of a first contact's frame;
		# _damage_ensure applies the result on a later frame, _damage_parts_finish)
		if _ev("FM3_DMG_ASYNC") != "0" and _ev("FM3_SCUFF_TEST") == "":
			st_["task"] = WorkerThreadPool.add_task(_damage_match_task.bind(st_), false, "fm3 damage match")
			_dmg_match[car] = st_
			return
		_damage_match_task(st_)
	_damage_parts_finish(st_)


static func _damage_match_task(st: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	st["rs"] = (st["nat"] as Object).call("damage_match_all", st["nsrc"], st["npsrc"], st["nverts"])
	st["tmt"] = int(st["tmt"]) + Time.get_ticks_usec() - t0


# The damage data's last steps, on the main thread: the matched parts kept, the damage texture on the paint.
func _damage_parts_finish(st: Dictionary) -> void:
	var car = st["car"]
	var parts: Array = st["parts"]
	var groups_: Array = st["groups"]
	var path: String = st["path"]
	var job: Dictionary = st["job"]
	var missed: int = st["missed"]
	var total: int = st["total"]
	var tq_: Array = st["tq"]
	var tsa_: int = st["tsa"]
	var tmt_: int = st["tmt"]
	var rs_: Array = st.get("rs", [])
	for k_ in rs_.size():
		if not is_instance_valid(st["nparts"][k_]):
			continue
		missed += int(rs_[k_][1])
		total += (st["nverts"][k_] as PackedVector3Array).size()
		parts.append([st["nparts"][k_], st["nverts"][k_], rs_[k_][0]])
	tq_.append(Time.get_ticks_usec())
	_dmg_parts[car] = parts
	_dmg_pre.erase(car)  # (another car at the same address)
	_dmg_ahead_done.erase(car)
	_dmg_groups[car] = groups_
	# the car's damage texture on its paint (tools/fm3_car_damage_tex.py)
	var dpath := path.get_basename().trim_suffix("_damage") + "_tex/damage_lod0.png"
	if FileAccess.file_exists(dpath):
		var tdt_ := Time.get_ticks_usec()
		var dimg: Image = job["img"] if job.has("img") else Image.load_from_file(dpath)
		if dimg != null and not job.has("img"):
			dimg.generate_mipmaps()
		if dimg != null:
			var dtex := ImageTexture.create_from_image(dimg)
			var np_ := 0
			for p in parts:
				var m := p[0] as MeshInstance3D
				for si in m.get_surface_override_material_count():
					var sm := m.get_surface_override_material(si) as ShaderMaterial
					if sm != null and sm.shader == CARPAINT_SHADER:
						sm.set_shader_parameter("damage_tex", dtex)  # (has_damage once its mesh carries the amounts)
						np_ += 1
			print("world_view: car %08X damage texture on %d paint surfaces (%d ms)" % [car, np_, (Time.get_ticks_usec() - tdt_) / 1000])
	# ... and its broken lamps (2026-12-13; FM3_LAMP_DAMAGE=0: never)
	var lpath := dpath.get_base_dir().path_join("damagelights_lod0.png")
	if FileAccess.file_exists(lpath) and _ev("FM3_LAMP_DAMAGE") != "0":
		var limg := Image.load_from_file(lpath)
		if limg != null:
			limg.generate_mipmaps()
			var ltex := ImageTexture.create_from_image(limg)
			var nl_ := 0
			for p in parts:
				var m := p[0] as MeshInstance3D
				for si in m.get_surface_override_material_count():
					var sm := m.get_surface_override_material(si) as ShaderMaterial
					if sm != null and (sm.shader.resource_path.ends_with("fm3_lamp_game.gdshader") or (sm.shader == CARGLASS_SHADER and sm.get_shader_parameter("game_lens") == true)):
						sm.set_shader_parameter("damagelights_tex", ltex)
						nl_ += 1
			print("world_view: car %08X broken-lamp texture on %d lamp surfaces" % [car, nl_])
	print("world_view: car %08X damage directions on %d meshes (%d of %d vertices not found by position; ms: parse %d, parts %d (arrays %d, match %d), texture %d)" % [
		car, parts.size(), missed, total, (tq_[1] - tq_[0]) / 1000, (tq_[2] - tq_[1]) / 1000, tsa_ / 1000, tmt_ / 1000, (Time.get_ticks_usec() - tq_[2]) / 1000])


# CUSTOM0's floats a vertex (the paint's damage amounts 1, the cockpit's bump UV 2), and its format flags for a new surface.
static func _c0_width(arrays: Array) -> int:
	var c = arrays[Mesh.ARRAY_CUSTOM0] if arrays.size() > Mesh.ARRAY_CUSTOM0 else null
	return maxi(1, (c as PackedFloat32Array).size() / maxi(1, (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size())) if c is PackedFloat32Array else 0


static func _c0_flags(arrays: Array) -> int:
	var w := _c0_width(arrays)
	return 0 if w == 0 else ((Mesh.ARRAY_CUSTOM_RG_FLOAT if w == 2 else Mesh.ARRAY_CUSTOM_R_FLOAT) << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)


# One surface from arrays (with the damage amounts in CUSTOM0 as one float when present) and its material.
static func _surface_mesh(prim: int, arrays: Array, mat: Material) -> ArrayMesh:
	var flags := _c0_flags(arrays)
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(prim, arrays, [], {}, flags)
	am.surface_set_material(0, mat)
	am.set_meta("fm3_sa", [arrays])  # (2026-12-08: _surface_arrays reads these, no GPU read-back)
	return am


func _dmg_key(v: Vector3) -> Vector3i:
	return Vector3i(roundi(v.x * 2000.0), roundi(v.y * 2000.0), roundi(v.z * 2000.0))


func _damage_update() -> void:
	var now := Time.get_ticks_msec()
	if _ev("FM3_DAMAGE_LOG") == "1" and now - _dmg_log_at > 5000:
		_dmg_log_at = now
		var parts_ := []
		for c in _dmg_count:
			parts_.append("%08X %d pk mask %d%s%s" % [c, _dmg_count[c], int(_dmg_chunks.get(c, 0)), " dirty" if _dmg_dirty.has(c) else "", " parts" if _dmg_parts.has(c) else ""])
		print("world_view: damage packets: " + ", ".join(parts_))
	# (the work is spread over frames: about 3 ms a frame, a part's mesh at a time)
	var t_end := Time.get_ticks_usec() + 1000  # (2026-12-08: 1 ms a frame, was 3: a job's ~5 ms over ~5 frames, no frame-time spikes)
	while Time.get_ticks_usec() < t_end:
		if _dmg_job.is_empty():
			var start = null
			for car in _dmg_dirty.keys():
				var ready_ := _dmg_parts.has(car) or (_dmg_pending.has(car) and _dmg_load_frame != _frames) \
						or (_dmg_match.has(car) and WorkerThreadPool.is_task_completed(int(_dmg_match[car]["task"])))
				if ready_ and (not _dmg_applied.has(car) or now - int(_dmg_applied[car]) >= 500):
					start = car
					break
			if start == null:
				return
			_dmg_dirty.erase(start)
			_dmg_applied[start] = now
			_damage_start(start)
			continue
		_damage_step()


# Big-endian floats to host (2026-12-08: in C++ with our build, FM3Live.be_floats; the GDScript byte loop took ~1-2 ms
# for a 32000-byte table, twice for each new table: the deformation and the sparks).
func _be_floats(raw: PackedByteArray) -> PackedFloat32Array:
	var nat_ = _fm3_live()
	if nat_ != null and nat_.has_method("be_floats") and _ev("FM3_DMG_VERIFY") != "1":
		return nat_.call("be_floats", raw)
	var sw := PackedByteArray()
	sw.resize(raw.size())
	for i in range(0, raw.size() - 3, 4):
		sw[i] = raw[i + 3]
		sw[i + 1] = raw[i + 2]
		sw[i + 2] = raw[i + 1]
		sw[i + 3] = raw[i]
	var gd_ := sw.to_float32_array()
	if nat_ != null and nat_.has_method("be_floats"):
		# (FM3_DMG_VERIFY=1: the C++ swap against this one)
		var cpp_: PackedFloat32Array = nat_.call("be_floats", raw)
		print("world_view: damage verify be_floats: %s (%d floats)" % ["same" if cpp_ == gd_ else "DIFFERENT", gd_.size()])
	return gd_


# A car's new table: big-endian floats to host, and the job over its parts (none if it is undamaged and never moved).
func _damage_start(car) -> void:
	var tab := _be_floats(_dmg_raw[car])
	var any := tab.count(0.0) != tab.size()  # (2026-12-08: natively)
	if not any and not _dmg_moved.has(car):
		return  # (undamaged and never moved: nothing to do)
	_body_merge_free(car)  # (the job deforms the parts' own meshes: they come back first)
	_bmerge_dmg_ms[car] = Time.get_ticks_msec()
	_bmerge_recheck_ms = Time.get_ticks_msec() + 4100
	if not _damage_ensure(car):
		if _dmg_pending.has(car) or _dmg_match.has(car):
			_dmg_dirty[car] = true  # (its load waits a frame: one a frame)
			_dmg_applied.erase(car)
		return
	_dmg_moved[car] = true
	var lat: Array = _dmg_lat[car]
	# (2026-12-08: keyed by the lattice's origin and extent only: the preparation (_damage_prepare) uses nothing else, and
	# lat[2] / lat[3] (the amounts' clamps) change with the damage, which threw the prepared parts away at every new table:
	# each job prepared every part again (per-vertex GDScript and a GPU read-back of its mesh), cars_state ~1.1 ms a frame)
	var key := str([lat[0], lat[1]])
	if not _dmg_pre.has(car) or String(_dmg_pre[car][0]) != key:
		_dmg_pre[car] = [key, []]
	_dmg_job = {"car": car, "tab": tab, "any": any, "i": 0, "moved": 0, "nv": 0, "t0": Time.get_ticks_usec(), "us": 0}


# Collision sparks (2026-11-27): the game draws them in its skipped world steps too. A burst where a car's damage table
# grew since its last table: the lattice cell with the largest increase (its centre, from the lattice origin and extent,
# through the car's body mesh to the world), flying outward from the car's centre. The game's numbers: particles.xml
# <spark><collision> (25 sparks, lifetimes 0.7-1.0 s, 5-20 m/s, drag 0.6, streaks 0.1-0.2 m long) and Sparks1.xml
# (additive, orange 1 / 0.59 / 0.04 to 1 / 0.39 / 0.2). A bigger increase, more sparks. FM3_SPARKS=0 off.
var _spark_prev := {}  # car -> the car's last damage table (host floats)
var _spark_changed := {}  # car -> true: a chunk of its table changed since the last complete one
var _spark_pool := []  # GPUParticles3D, used in turn
var _spark_next := 0
var _spark_proc: ParticleProcessMaterial = null
var _spark_mesh: ArrayMesh = null
var _spark_test := {}  # car -> msec of its last test burst (FM3_FX_TEST=3)


func _sparks_from_damage(car, tab: PackedFloat32Array) -> void:
	var prev = _spark_prev.get(car)
	_spark_prev[car] = tab
	if _ev("FM3_SPARKS") == "0" or not _dmg_parts.has(car):
		return
	var pv := PackedFloat32Array()
	if prev == null:
		pv.resize(8000)  # (the first damaged table: undamaged before it)
	else:
		pv = prev
	var best := 0.0
	var bc := -1
	for c in 1000:
		var d := 0.0
		for k in 8:
			d = maxf(d, tab[c * 8 + k] - pv[c * 8 + k])
		if d > best:
			best = d
			bc = c
	if bc < 0 or best < 0.004:
		return
	var parts: Array = _dmg_parts[car]
	if parts.is_empty() or not is_instance_valid(parts[0][0]):
		return
	var lat: Array = _dmg_lat[car]
	var org: Vector3 = lat[0]
	var inv: Vector3 = lat[1] * 10.0
	var g := Vector3(bc % 10, (bc / 10) % 10, bc / 100) + Vector3(0.5, 0.5, 0.5)
	var loc := org + Vector3(g.x / inv.x, g.y / inv.y, g.z / inv.z)
	var mid := org + Vector3(5.0 / inv.x, 5.0 / inv.y, 5.0 / inv.z)
	var xf := (parts[0][0] as MeshInstance3D).global_transform
	_spark_burst(xf * loc, (xf.basis * (loc - mid)).normalized(), clampf(best * 4.0, 0.3, 1.0))
	print("world_view: car %08X sparks (damage +%.2f, cell %d)" % [car, best, bc])


func _spark_burst(at: Vector3, out: Vector3, strength: float) -> void:
	if _spark_proc == null:
		_spark_proc = ParticleProcessMaterial.new()
		_spark_proc.direction = Vector3(0, 1, 0)
		_spark_proc.spread = 40.0
		_spark_proc.initial_velocity_min = 3.0
		_spark_proc.initial_velocity_max = 10.0
		_spark_proc.damping_min = 8.0  # (the game's drag: streaks that stop within a metre or two)
		_spark_proc.damping_max = 12.0
		_spark_proc.gravity = Vector3(0, -9.8, 0)
		_spark_proc.particle_flag_align_y = true
		_spark_proc.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		_spark_proc.emission_sphere_radius = 0.2  # (random_position_offset)
		var gr := Gradient.new()
		gr.set_color(0, Color(1.0, 0.592, 0.039, 1.0))
		gr.set_color(1, Color(1.0, 0.388, 0.196, 0.0))
		var grt := GradientTexture1D.new()
		grt.gradient = gr
		_spark_proc.color_ramp = grt
		# a streak: two crossed thin quads along Y (the particle's velocity)
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for ax in [Vector3(0.012, 0, 0), Vector3(0, 0, 0.012)]:
			var a: Vector3 = ax
			var q := [-a + Vector3(0, -0.08, 0), a + Vector3(0, -0.08, 0), a + Vector3(0, 0.08, 0), -a + Vector3(0, 0.08, 0)]
			for i in [0, 1, 2, 0, 2, 3]:
				st.add_vertex(q[i])
		_spark_mesh = st.commit()
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.vertex_color_use_as_albedo = true
		m.albedo_color = Color(1.6, 1.6, 1.6)  # (a little over 1: additive sparks glow, still orange)
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.disable_receive_shadows = true
		_spark_mesh.surface_set_material(0, m)
	if _spark_pool.size() < 8:
		var e := GPUParticles3D.new()
		e.amount = 25
		e.lifetime = 1.0
		e.one_shot = true
		e.explosiveness = 0.9
		e.local_coords = false
		e.process_material = _spark_proc
		e.draw_pass_1 = _spark_mesh
		e.emitting = false
		e.visibility_aabb = AABB(Vector3(-15, -15, -15), Vector3(30, 30, 30))
		e.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(e)
		_spark_pool.append(e)
	var em: GPUParticles3D = _spark_pool[_spark_next % _spark_pool.size()]
	_spark_next += 1
	var o := out
	o.y = maxf(o.y, 0.0) + 0.15
	o = o.normalized()
	em.global_transform = Transform3D(Basis(Quaternion(Vector3(0, 1, 0), o)), at)
	em.amount_ratio = strength
	em.restart()
	em.emitting = true


# Each vertex with a direction: its cell (x 8, the table's float index) and its place in the cell, once per lattice.
func _damage_prepare(car, p: Array) -> Array:
	var lat: Array = _dmg_lat[car]
	var org: Vector3 = lat[0]
	var inv: Vector3 = lat[1] * 10.0
	var orig: PackedVector3Array = p[1]
	var dirs: PackedFloat32Array = p[2]
	var vi := PackedInt32Array()
	var cell := PackedInt32Array()
	var fr := PackedVector3Array()
	var dv := PackedVector3Array()
	for i in orig.size():
		var d := Vector3(dirs[3 * i], dirs[3 * i + 1], dirs[3 * i + 2])  # (zero for parts that do not dent: their scuffs)
		var q := orig[i]
		var g := Vector3((q.x - org.x) * inv.x, (q.y - org.y) * inv.y, (q.z - org.z) * inv.z)
		var f := g.floor()
		vi.append(i)
		cell.append((int(clampf(f.z, 0.0, 9.0)) * 100 + int(clampf(f.y, 0.0, 9.0)) * 10 + int(clampf(f.x, 0.0, 9.0))) * 8)
		fr.append(g - f)
		dv.append(d)
	return [vi, cell, fr, dv]


func _damage_step() -> void:
	var t0 := Time.get_ticks_usec()
	var j := _dmg_job
	var car = j["car"]
	var parts: Array = _dmg_parts[car]
	var i := int(j["i"])
	if i >= parts.size():
		print("world_view: car %08X damage applied: %d of %d vertices moved (%d us over %d ms)" % [car, int(j["moved"]), int(j["nv"]), int(j["us"]), (Time.get_ticks_usec() - int(j["t0"])) / 1000])
		_dmg_job = {}
		return
	j["i"] = i + 1
	var p: Array = parts[i]
	var m := p[0] as MeshInstance3D
	if not is_instance_valid(m) or not (m.mesh is ArrayMesh):
		return
	var pre_all: Array = _dmg_pre[car][1]
	while pre_all.size() <= i:
		pre_all.append(null)
	if pre_all[i] == null:
		pre_all[i] = _damage_prepare(car, p)
		var am0 := m.mesh as ArrayMesh
		pre_all[i].append_array([_surface_arrays(am0, 0).duplicate(), am0.surface_get_material(0), am0.surface_get_primitive_type(0)])
	var pre: Array = pre_all[i]
	var orig: PackedVector3Array = p[1]
	var out := orig
	var moved := 0
	var amts := PackedFloat32Array()
	amts.resize(orig.size())
	var nat_dm = _fm3_live()
	if nat_dm != null and nat_dm.has_method("damage_deform"):
		# (2026-12-08: the per-vertex loop below in C++, the same arithmetic: most of the job's up to 3 ms a frame)
		var lat_: Array = _dmg_lat[car]
		var hi_ := float(lat_[3])
		if hi_ <= float(lat_[2]):
			hi_ = 1.0
		var r_: Array = nat_dm.call("damage_deform", orig, pre[0], pre[1], pre[2], pre[3], j["tab"], float(lat_[2]), hi_, bool(j["any"]))
		out = r_[0]
		amts = r_[1]
		moved = int(r_[2])
		if _ev("FM3_DMG_VERIFY") == "1" and bool(j["any"]):
			# (test: the GDScript loop on the same inputs; the largest difference in position and amount)
			var tab_v: PackedFloat32Array = j["tab"]
			var dp_ := 0.0
			var da_ := 0.0
			for k in (pre[0] as PackedInt32Array).size():
				var c: int = pre[1][k]
				var f: Vector3 = pre[2][k]
				var l0 := lerpf(tab_v[c + 4], tab_v[c], f.y)
				var l1 := lerpf(tab_v[c + 5], tab_v[c + 1], f.y)
				var l2 := lerpf(tab_v[c + 6], tab_v[c + 2], f.y)
				var l3 := lerpf(tab_v[c + 7], tab_v[c + 3], f.y)
				var amt := clampf(clampf(lerpf(lerpf(l0, l3, f.z), lerpf(l1, l2, f.z), f.x), 0.0, 1.0), float(lat_[2]), hi_)
				var vv: int = pre[0][k]
				da_ = maxf(da_, absf(amt - amts[vv]) if amt != 0.0 else 0.0)
				if amt != 0.0 and pre[3][k] != Vector3.ZERO:
					dp_ = maxf(dp_, (orig[vv] + pre[3][k] * amt).distance_to(out[vv]))
			print("world_view: damage verify %08X part %d: max position difference %.9f, amount %.9f" % [car, i, dp_, da_])
	elif bool(j["any"]):
		out = orig.duplicate()
		var tab: PackedFloat32Array = j["tab"]
		var lat: Array = _dmg_lat[car]
		var lo := float(lat[2])
		var hi := float(lat[3])
		if hi <= lo:
			hi = 1.0
		var vi: PackedInt32Array = pre[0]
		var cell: PackedInt32Array = pre[1]
		var fr: PackedVector3Array = pre[2]
		var dv: PackedVector3Array = pre[3]
		for k in vi.size():
			var c := cell[k]
			var f := fr[k]
			# (first float4 = the cell's corners at y + 1, second at y; components (x0 z0), (x1 z0), (x1 z1), (x0 z1))
			var l0 := lerpf(tab[c + 4], tab[c], f.y)
			var l1 := lerpf(tab[c + 5], tab[c + 1], f.y)
			var l2 := lerpf(tab[c + 6], tab[c + 2], f.y)
			var l3 := lerpf(tab[c + 7], tab[c + 3], f.y)
			var amt := clampf(clampf(lerpf(lerpf(l0, l3, f.z), lerpf(l1, l2, f.z), f.x), 0.0, 1.0), lo, hi)
			if amt != 0.0:
				amts[vi[k]] = amt
				if dv[k] != Vector3.ZERO:
					out[vi[k]] = orig[vi[k]] + dv[k] * amt
					moved += 1
	j["moved"] = int(j["moved"]) + moved
	j["nv"] = int(j["nv"]) + orig.size()
	var arrays: Array = (pre[4] as Array).duplicate()
	arrays[Mesh.ARRAY_VERTEX] = out
	arrays[Mesh.ARRAY_CUSTOM0] = amts  # (the paint's scuffs: fm3_carpaint.gdshader damage_tex)
	if m.has_meta("idx_now"):
		arrays[Mesh.ARRAY_INDEX] = m.get_meta("idx_now")
	m.mesh = _surface_mesh(int(pre[6]), arrays, pre[5])
	for si in m.get_surface_override_material_count():
		var sm := m.get_surface_override_material(si) as ShaderMaterial
		if sm != null and (sm.shader == CARPAINT_SHADER or sm.get_shader_parameter("damagelights_tex") != null):
			sm.set_shader_parameter("has_damage", true)  # (CUSTOM0 holds the amounts now; before, it is undefined)
	j["us"] = int(j["us"]) + Time.get_ticks_usec() - t0


# Parts knocked off ("FM3P" v2, 2026-11-27; FM3-ReGPU live_camera.cpp PartsProbeDone): after a crash the game reports
# the sizes of the vertex buffers it draws on the car and of those it draws elsewhere (loose). A library part whose
# buffer sizes (<car>_damage.bin v3) are among the loose ones and not on the car is hidden: a whole mesh, or its
# triangles in a merged one. Applied only when most of the car's
# parts are found (the car drawn at full detail; far away the game draws other buffers). FM3_PARTS=0 off.
var _dmg_groups := {}  # car -> [[the part's buffer sizes, [glTF mesh index, ...]], ...]
var _parts_hidden := {}  # car -> {glTF mesh index: true}
var _parts_base_loose := {}  # car -> {buffer size: true} drawn at their own transforms while the car had no damage


# The loose parts drawn (2026-11-27, FM3P v3): a copy of each part's meshes (its own mesh, or its triangles out of a
# merged one) at the world matrix the game drew it with; replaced at each report (they lie where they came to rest).
var _debris := {}  # car -> [MeshInstance3D, ...]
var _car_hist := {}  # car -> its last streamed matrices (_loose_on_car)


func _parts_debris(car, debris: Array) -> void:
	for d in _debris.get(car, []):
		if is_instance_valid(d):
			(d as Node).queue_free()
	var made := []
	for de in debris:
		var want := {}
		for mi_ in de[0]:
			want[int(mi_)] = true
		for p in _dmg_parts.get(car, []):
			var m := p[0] as MeshInstance3D
			if not is_instance_valid(m) or not (m.mesh is ArrayMesh):
				continue
			var am := m.mesh as ArrayMesh
			var arrays := _surface_arrays(am, 0).duplicate()  # (a copy: its index list is replaced below)
			var nm_ := String(m.name)
			if m.has_meta("src_ranges"):
				var rg: PackedInt32Array = m.get_meta("src_ranges")
				var idx0: PackedInt32Array = m.get_meta("idx0") if m.has_meta("idx0") else arrays[Mesh.ARRAY_INDEX]
				var keep := PackedInt32Array()
				for r in range(0, rg.size(), 3):
					if want.has(rg[r]):
						for t in range(0, idx0.size(), 3):
							if idx0[t] >= rg[r + 1] and idx0[t] < rg[r + 2]:
								keep.append(idx0[t])
								keep.append(idx0[t + 1])
								keep.append(idx0[t + 2])
				if keep.is_empty():
					continue
				arrays[Mesh.ARRAY_INDEX] = keep
			elif not want.has(int(nm_.get_slice("_", nm_.get_slice_count("_") - 1))):
				continue
			var dm := MeshInstance3D.new()
			dm.mesh = _surface_mesh(am.surface_get_primitive_type(0), arrays, am.surface_get_material(0))
			for si in m.get_surface_override_material_count():
				dm.set_surface_override_material(si, m.get_surface_override_material(si))
			dm.layers = m.layers
			root.add_child(dm)
			dm.global_transform = de[1]
			made.append(dm)
	_debris[car] = made
	if not debris.is_empty():
		print("world_view: car %08X: %d loose parts drawn (%d meshes)" % [car, debris.size(), made.size()])


# Whether a part the game draws at its own matrix lies where it sits on the car (a moving part: the steering wheel),
# not off it: its vertices' centre through that matrix against the same centre on the car in its recent streamed
# frames.
func _loose_on_car(car, mesh_ids, xf: Transform3D) -> bool:
	if not _car_inv.has(car):
		return false
	var want := {}
	for mi_ in mesh_ids:
		want[int(mi_)] = true
	for p in _dmg_parts.get(car, []):
		var m := p[0] as MeshInstance3D
		if not is_instance_valid(m) or not (m.mesh is ArrayMesh):
			continue
		var verts: PackedVector3Array = _surface_arrays((m.mesh as ArrayMesh), 0)[Mesh.ARRAY_VERTEX]
		var c := Vector3.ZERO
		var n := 0
		if m.has_meta("src_ranges"):
			var rg: PackedInt32Array = m.get_meta("src_ranges")
			for r in range(0, rg.size(), 3):
				if want.has(rg[r]):
					for v in range(rg[r + 1], mini(rg[r + 2], verts.size())):
						c += verts[v]
						n += 1
		else:
			var nm_ := String(m.name)
			if not want.has(int(nm_.get_slice("_", nm_.get_slice_count("_") - 1))):
				continue
			for v in verts:
				c += v
			n = verts.size()
		if n == 0:
			continue
		c /= float(n)
		var offset := Transform3D.IDENTITY
		for part in _car_parts:
			if part[0] == m:
				offset = part[2]
				break
		# (the probe's frame is not the newest one by the time its report arrives (5-6 m back at racing speed): the
		# nearest of the car's last ~3 s of streamed frames)
		var d := INF
		var wc := xf * c
		for a_ in _car_hist.get(car, []):
			d = minf(d, wc.distance_to((a_ as Transform3D) * (_car_inv[car] as Transform3D) * offset * c))
		if _ev("FM3_PARTS_LOG") == "1":
			print("world_view: car %08X: loose part %s centre %.2f m from its place on the car" % [car, str(mesh_ids), d])
		return d < 0.35
	return false


func _parts_packet(b: PackedByteArray) -> void:
	if _ev("FM3_PARTS") == "0":
		return
	var car := int(b.decode_u32(8))
	# (a car without damage has lost nothing: what it draws at its own transforms then (moving parts) is remembered
	# and never taken for a part that came off; FM3_PARTS_BASE=0 off)
	var base_on := _ev("FM3_PARTS_BASE") != "0"
	if base_on and not _damage_any(car):
		var bl: Dictionary = _parts_base_loose.get(car, {})
		for i in mini(int(b.decode_u32(16)), 24):
			bl[int(b.decode_u32(820 + 4 * i))] = true
		_parts_base_loose[car] = bl
	if not _damage_any(car) and (_parts_hidden.get(car, {}) as Dictionary).is_empty():
		return  # (an undamaged car: its parts are all on; its damage data may be there already, _damage_ahead)
	if not _dmg_groups.has(car) and not _damage_ensure(car):
		return
	# (v3: header 20 bytes, 200 sizes on the car, 24 loose sizes at 820, their matrices at 916: 12 floats each)
	var sizes := {}
	var loose := {}  # size -> [Transform3D, ...]
	var n_on := mini(int(b.decode_u32(12)), 200)
	var n_off := mini(int(b.decode_u32(16)), 24)
	for i in n_on:
		sizes[int(b.decode_u32(20 + 4 * i))] = true
	var axs := Vector3(_live_axes[0], _live_axes[1], _live_axes[2])
	for i in n_off:
		var o := 916 + 48 * i
		var rows := []
		for rr in 4:
			rows.append(Vector3(b.decode_float(o + 12 * rr), b.decode_float(o + 12 * rr + 4), b.decode_float(o + 12 * rr + 8)) * axs)
		var z := int(b.decode_u32(820 + 4 * i))
		if not loose.has(z):
			loose[z] = []
		loose[z].append(Transform3D(Basis(rows[0], rows[1], rows[2]), rows[3]))
	if base_on:
		if not _damage_any(car):
			loose = {}
		else:
			for z in (_parts_base_loose.get(car, {}) as Dictionary):
				loose.erase(z)
	var groups: Array = _dmg_groups[car]
	var found := 0
	var hidden := {}
	var debris := []  # [[glTF mesh indices], Transform3D]: the loose parts, drawn where the game draws them
	for g in groups:
		var on_car := false
		var off := false
		for z in (g[0] as PackedInt32Array):
			on_car = on_car or sizes.has(z)
			off = off or loose.has(z)
		if on_car:
			found += 1
		elif off:
			# (2026-12-05, user video: a steering wheel left floating on the track after a crash) a moving part of the
			# car itself (the exterior model's steering wheel, drawn at its own turning matrix) is drawn at its own
			# matrix too: once the car had damage it was taken for a part that came off, hidden and its copy left where
			# the car was. A "loose" part whose own centre is where it sits on the car (within 0.35 m) is on the car.
			# FM3_PARTS_ONCAR=0: as before.
			var lz := -1
			for z in (g[0] as PackedInt32Array):
				if loose.has(z):
					lz = z
					break
			if lz >= 0 and _ev("FM3_PARTS_ONCAR") != "0" and _loose_on_car(car, g[1], loose[lz][0]):
				found += 1
				continue
			# (drawn, but at its own translation: off the car, hanging or lying on the ground; a part not drawn at all
			# may only be culled or drawn by a shader the probe does not see, so it stays)
			for mi_ in g[1]:
				hidden[int(mi_)] = true
			for z in (g[0] as PackedInt32Array):
				if loose.has(z):
					debris.append([g[1], loose[z][0]])
					break
	if groups.is_empty() or found * 10 < groups.size() * 6:
		if _ev("FM3_PARTS_LOG") == "1":
			var gs := []
			for g in groups:
				gs.append(g[0])
			print("world_view: car %08X parts: %d of %d library parts' sizes among the %d drawn: left as they are (sizes %s; library %s)" % [car, found, groups.size(), sizes.size(), str(sizes.keys()), str(gs)])
		return  # (not drawn at full detail: these sizes say nothing about its parts)
	_parts_debris(car, debris)
	var old: Dictionary = _parts_hidden.get(car, {})
	if old.keys() == hidden.keys():
		return
	_body_merge_free(car)  # (the cut below rewrites the parts' own meshes and their visibility)
	_bmerge_dmg_ms[car] = Time.get_ticks_msec()
	_bmerge_recheck_ms = Time.get_ticks_msec() + 4100
	_parts_hidden[car] = hidden
	var n := 0
	for p in _dmg_parts.get(car, []):
		var m := p[0] as MeshInstance3D
		if not is_instance_valid(m):
			continue
		if not m.has_meta("src_ranges"):
			var nm_ := String(m.name)
			var off := hidden.has(int(nm_.get_slice("_", nm_.get_slice_count("_") - 1)))
			if m.visible == off:
				m.visible = not off
				n += 1
			continue
		# a merged mesh: its triangles of hidden parts left out
		var am := m.mesh as ArrayMesh
		if am == null:
			continue
		if not m.has_meta("idx0"):
			m.set_meta("idx0", _surface_arrays(am, 0)[Mesh.ARRAY_INDEX])
		var idx0: PackedInt32Array = m.get_meta("idx0")
		var rg: PackedInt32Array = m.get_meta("src_ranges")
		var cut := []
		for r in range(0, rg.size(), 3):
			if hidden.has(rg[r]):
				cut.append(Vector2i(rg[r + 1], rg[r + 2]))
		var idx := idx0
		if not cut.is_empty():
			idx = PackedInt32Array()
			for t in range(0, idx0.size(), 3):
				var v := idx0[t]
				var keep := true
				for c in cut:
					if v >= c.x and v < c.y:
						keep = false
						break
				if keep:
					idx.append(idx0[t])
					idx.append(idx0[t + 1])
					idx.append(idx0[t + 2])
		m.set_meta("idx_now", idx)
		var arrays := _surface_arrays(am, 0).duplicate()  # (a copy, as above)
		arrays[Mesh.ARRAY_INDEX] = idx
		m.mesh = _surface_mesh(am.surface_get_primitive_type(0), arrays, am.surface_get_material(0))
		n += 1
	print("world_view: car %08X parts: %d of %d on the car, %d meshes changed (hidden mesh parts: %s)" % [car, found, groups.size(), n, str(hidden.keys())])


const WHEEL_RADIUS := 0.31  # m (FM3's cars' wheels are ~0.28-0.34 m; at speed the blurred wheel hides the difference)
var _spin_prev := {}  # car -> [origin, msec]
var _spin_angle := {}  # car -> radians turned so far


# Tyre smoke and skid marks (2026-11-27): the game draws them in the world steps stage B skips, so the viewer makes its
# own from each wheel's lateral slip: the angle between the wheel's ground velocity (its centre between viewer frames)
# and its rolling direction (its axle from the streamed wheel matrix, steering included), for every car. The smoke
# follows the game's Media\Effects\particles.xml tire_smoke (lifetimes 0.3-4 s, growing ~0.1-4 m/s, velocity damping
# 0.6, alpha at most 90 / 255, the top-left quarter of Effects\smoke.dds: tools/fm3_effects.py -> out/effects); the
# marks use Media\Treadmark.dds. The game's slip threshold is in its code, not its files: here smoke from 8 degrees,
# full at 23, above 5 m/s (FM3_FX_SLIP=<from>,<full>). FM3_FX=0 off.
var _fx_emit := {}  # car * 4 + wheel -> GPUParticles3D
var _fx_prev := {}  # car * 4 + wheel -> [wheel centre, msec]
var _fx_last_mark := {}  # car * 4 + wheel -> the last skid mark point
var _fx_ready := false
var _fx_proc: ParticleProcessMaterial = null
var _fx_quad: QuadMesh = null
var _fx_dust_proc: ParticleProcessMaterial = null
var _fx_dust_quad: QuadMesh = null
var _fx_dust := {}  # (car * 4 + wheel) * 4 + kind -> GPUParticles3D (1 dust, 2 grass, 3 dirt)
var _fx_loose := {}  # kind -> [ParticleProcessMaterial, QuadMesh, lifetime]
var _surf_flags := []  # surface byte -> {smoke, dust, grass, dirt} (out/effects/surfaces.json, surfaceTypes.xml order)
var _car_surf := {}  # car -> PackedByteArray per wheel ("FM3B" v3: the surface byte)
var _skid_mm: MultiMesh = null
var _skid_next := 0
const SKID_MAX := 6000


func _fx_setup() -> bool:
	if _fx_ready:
		return _fx_proc != null
	_fx_ready = true
	var base := _gltf_path.get_base_dir().path_join("../effects").simplify_path()
	if not FileAccess.file_exists(base + "/smoke.png"):
		print("world_view: no tyre smoke textures (%s: tools/fm3_effects.py)" % base)
		return false
	# (a track's own atlas when it has one: the same layout, its dust / grass / dirt in the track's colours)
	var own := base + "/smoke_" + _gltf_path.get_file().get_basename().to_lower() + ".png"
	var smoke := ImageTexture.create_from_image(Image.load_from_file(own if FileAccess.file_exists(own) else base + "/smoke.png"))
	_fx_proc = ParticleProcessMaterial.new()
	_fx_proc.direction = Vector3(0, 1, 0)
	_fx_proc.spread = 60.0
	_fx_proc.initial_velocity_min = 0.05
	_fx_proc.initial_velocity_max = 0.35
	_fx_proc.gravity = Vector3(0, 0.12, 0)
	_fx_proc.damping_min = 0.6
	_fx_proc.damping_max = 0.6
	_fx_proc.scale_min = 0.5
	_fx_proc.scale_max = 1.0
	var sc := Curve.new()
	sc.max_value = 8.0
	sc.add_point(Vector2(0.0, 0.3))
	sc.add_point(Vector2(0.25, 2.0))
	sc.add_point(Vector2(1.0, 6.0))
	var sct := CurveTexture.new()
	sct.curve = sc
	_fx_proc.scale_curve = sct
	var gr := Gradient.new()
	gr.set_color(0, Color(1, 1, 1, 0.0))
	gr.set_color(1, Color(1, 1, 1, 0.0))
	gr.add_point(0.06, Color(1, 1, 1, 90.0 / 255.0))
	gr.add_point(0.5, Color(1, 1, 1, 0.22))
	var grt := GradientTexture1D.new()
	grt.gradient = gr
	_fx_proc.color_ramp = grt
	_fx_quad = QuadMesh.new()
	_fx_quad.size = Vector2(1.0, 1.0)
	var qm := StandardMaterial3D.new()
	qm.albedo_texture = smoke
	qm.albedo_color = Color(0.85, 0.85, 0.86)
	qm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	qm.vertex_color_use_as_albedo = true
	qm.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	qm.uv1_scale = Vector3(0.5, 0.5, 1.0)  # (the tyre smoke's quarter of the atlas, particles.xml textureuwidth 0.5)
	qm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	qm.cull_mode = BaseMaterial3D.CULL_DISABLED
	qm.disable_receive_shadows = true
	_fx_quad.material = qm
	# dust off the track (particles.xml tire_dust: lifetimes 1-2.9 s, sizes 0.2-1.2 m growing 0.75-3.5 m/s, random
	# velocities up to 0.35 / 0.45 / 0.25, alpha at most 120 / 255; the atlas's top-right quarter)
	_fx_dust_proc = _fx_proc.duplicate() as ParticleProcessMaterial
	_fx_dust_proc.spread = 80.0
	_fx_dust_proc.initial_velocity_min = 0.2
	_fx_dust_proc.initial_velocity_max = 0.6
	_fx_dust_proc.damping_min = 0.0
	_fx_dust_proc.damping_max = 0.0
	var gd := Gradient.new()
	gd.set_color(0, Color(1, 1, 1, 0.0))
	gd.set_color(1, Color(1, 1, 1, 0.0))
	gd.add_point(0.08, Color(1, 1, 1, 120.0 / 255.0))
	gd.add_point(0.6, Color(1, 1, 1, 0.25))
	var gdt := GradientTexture1D.new()
	gdt.gradient = gd
	_fx_dust_proc.color_ramp = gdt
	_fx_dust_quad = _fx_quad.duplicate() as QuadMesh
	var dm := qm.duplicate() as StandardMaterial3D
	dm.albedo_color = Color(1, 1, 1)
	dm.uv1_offset = Vector3(0.5, 0.0, 0.0)
	_fx_dust_quad.material = dm
	_fx_loose[1] = [_fx_dust_proc, _fx_dust_quad, 2.8]
	# grass and dirt off loose surfaces (2026-11-28; particles.xml tire_grass: sizes 0.15-0.3, lifetimes ~0.5-1 s, alpha
	# 255, the atlas's bottom-left quarter; tire_dirt: 0.1-0.4 growing, ~0.5-2.8 s, alpha 200, bottom-right), thrown up and
	# falling back
	for kind in [2, 3]:
		var pr := _fx_dust_proc.duplicate() as ParticleProcessMaterial
		pr.spread = 50.0
		pr.initial_velocity_min = 1.0 if kind == 2 else 0.6
		pr.initial_velocity_max = 2.5 if kind == 2 else 1.8
		pr.gravity = Vector3(0, -6.0 if kind == 2 else -2.0, 0)
		pr.scale_min = 0.15 if kind == 2 else 0.1
		pr.scale_max = 0.3 if kind == 2 else 0.4
		var sc2 := Curve.new()
		sc2.max_value = 4.0
		sc2.add_point(Vector2(0.0, 1.0))
		sc2.add_point(Vector2(1.0, 1.3 if kind == 2 else 3.5))
		var sct2 := CurveTexture.new()
		sct2.curve = sc2
		pr.scale_curve = sct2
		var g2 := Gradient.new()
		g2.set_color(0, Color(1, 1, 1, 1.0 if kind == 2 else 200.0 / 255.0))
		g2.set_color(1, Color(1, 1, 1, 0.0))
		var g2t := GradientTexture1D.new()
		g2t.gradient = g2
		pr.color_ramp = g2t
		var q2 := _fx_quad.duplicate() as QuadMesh
		var m2 := qm.duplicate() as StandardMaterial3D
		m2.albedo_color = Color(1, 1, 1)
		m2.uv1_offset = Vector3(0.0 if kind == 2 else 0.5, 0.5, 0.0)
		q2.material = m2
		_fx_loose[kind] = [pr, q2, 1.0 if kind == 2 else 2.8]
	var sf := base + "/surfaces.json"
	if FileAccess.file_exists(sf):
		var sj = JSON.parse_string(FileAccess.get_file_as_string(sf))
		if sj is Array:
			_surf_flags = sj
	if FileAccess.file_exists(base + "/treadmark.png"):
		var pm := PlaneMesh.new()
		pm.size = Vector2(1.0, 1.0)
		var sm := StandardMaterial3D.new()
		sm.albedo_texture = ImageTexture.create_from_image(Image.load_from_file(base + "/treadmark.png"))
		sm.albedo_color = Color(0.08, 0.08, 0.08, 1.0)
		sm.vertex_color_use_as_albedo = true
		sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		sm.cull_mode = BaseMaterial3D.CULL_DISABLED
		sm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		sm.disable_receive_shadows = true
		pm.material = sm
		_skid_mm = MultiMesh.new()
		_skid_mm.transform_format = MultiMesh.TRANSFORM_3D
		_skid_mm.use_colors = true
		_skid_mm.mesh = pm
		_skid_mm.instance_count = SKID_MAX
		_skid_mm.visible_instance_count = 0
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = _skid_mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.custom_aabb = AABB(Vector3(-1e5, -1e4, -1e5), Vector3(2e5, 2e4, 2e5))
		root.add_child(mmi)
	print("world_view: tyre smoke and skid marks on (%s)" % (own if FileAccess.file_exists(own) else base + "/smoke.png"))
	return true


var _fx_logmax := {}
var _fx_log_ms := 0


# A library car no longer streamed (2026-11-27: a new race on the same track keeps the viewer, and the old race's car
# objects may be gone): after 4 s without its "FM3K" its model, loose parts and smoke are hidden; shown again if it comes
# back. Checked twice a second while others are still streamed.
var _gone_ms := 0


func _cars_gone_update() -> void:
	var now := Time.get_ticks_msec()
	if now - _gone_ms < 500 or _car_seen.is_empty() or (_feed_tag & 0x100) == 0:
		return  # (stage B only: there every known car is sent each frame; in stage A only those the game draws)
	_gone_ms = now
	var newest := 0
	for c in _car_seen:
		newest = maxi(newest, int(_car_seen[c]))
	if now - newest > 2000:
		return  # (nothing streamed now: the game paused or loading, keep everything as it is)
	for c in _car_scene:
		var gone: bool = now - int(_car_seen.get(c, 0)) > 4000
		var sc_ = _car_scene[c]
		if is_instance_valid(sc_) and (sc_ as Node3D).visible == gone:
			(sc_ as Node3D).visible = not gone
			for d in _debris.get(c, []):
				if is_instance_valid(d):
					(d as Node3D).visible = not gone
			print("world_view: car %08X %s" % [c, "gone (no stream for 4 s): hidden" if gone else "back: shown"])


var _fx_wheel_off := {}  # car -> [its _wheel_inv array, the inverses of its entries]


var _fx_dust_on := {}  # wheel key -> true: one of its dust emitters is emitting


func _fx_update(moves: Dictionary, wmoves: Dictionary) -> void:
	if _ev("FM3_FX") == "0" or not _fx_setup():
		return
	if _ev("FM3_FX_LOG") == "1" and Time.get_ticks_msec() - _fx_log_ms > 1000:
		_fx_log_ms = Time.get_ticks_msec()
		var parts_ := []
		for c_ in _fx_logmax:
			parts_.append("%08X %.1f" % [c_, float(_fx_logmax[c_])])
		if not parts_.is_empty():
			var em_n := 0
			for e_ in _fx_emit.values():
				em_n += int((e_ as GPUParticles3D).emitting)
			print("world_view: fx: max slip angle in the last second (degrees): %s; %d emitters smoking, %d skid mark pieces" % [", ".join(parts_), em_n, _skid_mm.visible_instance_count if _skid_mm != null else 0])
		_fx_logmax.clear()
	var lim := _ev("FM3_FX_SLIP").split_floats(",") if _ev("FM3_FX_SLIP") != "" else PackedFloat64Array([8.0, 23.0])
	var now := Time.get_ticks_msec()
	# (2026-12-07: the switches read once a call, the wheels' attach inverses inverted once a car, not per wheel a frame)
	var fx_log := _ev("FM3_FX_LOG") == "1"
	var fx_test := _ev("FM3_FX_TEST")
	for car in wmoves:
		if not moves.has(car) or not _wheel_inv.has(car):
			continue
		var body := moves[car] as Transform3D
		var up := body.basis.y.normalized()
		var ws: Array = wmoves[car]
		var winv: Array = _wheel_inv[car]
		var wo_ = _fx_wheel_off.get(car)
		if wo_ == null or not is_same(wo_[0], winv):
			var offs := []
			for k_ in winv.size():
				offs.append((winv[k_] as Transform3D).affine_inverse())
			wo_ = [winv, offs]
			_fx_wheel_off[car] = wo_
		var woffs: Array = wo_[1]
		for k in mini(ws.size(), 4):
			var key: int = int(car) * 4 + k
			var wt := (ws[k] as Transform3D) * (woffs[k] as Transform3D)
			var c := wt.origin
			var slip := 0.0
			var speed := 0.0
			if _fx_prev.has(key):
				var dt := float(now - int(_fx_prev[key][1])) / 1000.0
				if dt > 0.001 and dt < 0.25:
					var v: Vector3 = (c - (_fx_prev[key][0] as Vector3)) / dt
					v -= up * v.dot(up)
					speed = v.length()
					var ax := wt.basis.x
					ax -= up * ax.dot(up)
					if speed > 5.0 and ax.length() > 1e-4:
						slip = rad_to_deg(asin(clampf(absf(v.dot(ax.normalized())) / speed, 0.0, 1.0)))
			_fx_prev[key] = [c, now]
			if fx_log and slip > float(_fx_logmax.get(car, -1.0)):
				_fx_logmax[car] = slip
			var a := clampf((slip - lim[0]) / maxf(lim[1] - lim[0], 0.1), 0.0, 1.0)
			if fx_test == "1":
				a = 1.0  # (tests: every wheel smoking)
			if fx_test == "3" and k == 0 and now - int(_spark_test.get(car, 0)) > 1000:
				_spark_test[car] = now
				_spark_burst(c + up * 0.3, body.basis.z.normalized(), 1.0)  # (tests: sparks at each car's front wheel)
			var contact := c - up * WHEEL_RADIUS
			var em: GPUParticles3D = _fx_emit.get(key)
			if a > 0.02 and em == null:
				em = GPUParticles3D.new()
				em.amount = 48
				em.lifetime = 3.0
				em.local_coords = false
				em.process_material = _fx_proc
				em.draw_pass_1 = _fx_quad
				em.visibility_aabb = AABB(Vector3(-20, -5, -20), Vector3(40, 30, 40))
				em.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				root.add_child(em)
				_fx_emit[key] = em
			if em != null:
				# (2026-12-07: an emitter that is off is left alone: its particles are in world space, and its place and amount
				# only matter for new ones; setting them every frame sent each wheel's emitters to the rendering server)
				if a > 0.02:
					em.global_position = contact + up * 0.15
					if not em.emitting:
						em.emitting = true
					if em.amount_ratio != maxf(a, 0.05):
						em.amount_ratio = maxf(a, 0.05)
				elif em.emitting:
					em.emitting = false
			# off the road (2026-11-28): the wheel's surface byte ("FM3B" v3) picks the game's particles for that surface
			# (surfaceTypes.xml SmokeType: dust on sand / shoulder, grass on grass, dirt on dirt / gravel); without the
			# table, dust where the loose-surface value says so (the first version). More with speed.
			var kind := 0
			var sb_: PackedByteArray = _car_surf.get(car, PackedByteArray())
			# (2026-12-05, the user: "the entire grid has dirt clouds on their left wheels on asphalt": one wheel per car
			# reads 118, outside the 53 surfaces (the player's 0, 0, 0, 118 on asphalt), and fell back to the loose-surface
			# value, also off there. An unknown surface takes its axle partner's (FL FR RR RL: 0-1, 2-3); both unknown:
			# the loose value as before)
			var si_ := int(sb_[k]) if sb_.size() == 4 else 255
			if sb_.size() == 4 and si_ >= _surf_flags.size() and int(sb_[k ^ 1]) < _surf_flags.size():
				si_ = int(sb_[k ^ 1])
			if not _surf_flags.is_empty() and sb_.size() == 4 and si_ < _surf_flags.size():
				var fl: Dictionary = _surf_flags[si_]
				kind = 1 if int(fl.get("dust", 0)) == 1 else (2 if int(fl.get("grass", 0)) == 1 else (3 if int(fl.get("dirt", 0)) == 1 else 0))
				if int(fl.get("smoke", 1)) == 0:
					a = 0.0  # (no tyre smoke there)
					if _fx_emit.has(key):
						(_fx_emit[key] as GPUParticles3D).emitting = false
			else:
				var dl: PackedFloat32Array = _car_loose.get(car, PackedFloat32Array())
				if dl.size() == 4 and dl[k] > 0.5:
					kind = 1
			if fx_test == "2":
				kind = 1  # (tests: every wheel in dust)
			var dust := clampf(speed / 25.0, 0.15, 1.0) if kind > 0 and (speed > 3.0 or fx_test == "2") else 0.0
			if fx_test == "2":
				dust = 1.0
			# (2026-12-08: the three kinds' emitters looked at only while one may be on: dust now, or one still emitting;
			# 96 lookups a frame for 8 cars on the road)
			var any_dust_ := false
			for kk in ([1, 2, 3] if (dust > 0.0 or _fx_dust_on.has(key)) else []):
				var lk: int = key * 4 + int(kk)
				var de: GPUParticles3D = _fx_dust.get(lk)
				var on: bool = dust > 0.0 and kk == kind
				if on and de == null and _fx_loose.has(kk):
					de = GPUParticles3D.new()
					de.amount = 40
					de.lifetime = float(_fx_loose[kk][2])
					de.local_coords = false
					de.process_material = _fx_loose[kk][0]
					de.draw_pass_1 = _fx_loose[kk][1]
					de.visibility_aabb = AABB(Vector3(-20, -5, -20), Vector3(40, 30, 40))
					de.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					root.add_child(de)
					_fx_dust[lk] = de
				if de != null:
					if on:
						de.global_position = contact + up * 0.1
						if not de.emitting:
							de.emitting = true
						if de.amount_ratio != maxf(dust, 0.05):
							de.amount_ratio = maxf(dust, 0.05)
					elif de.emitting:
						de.emitting = false
					if de.emitting:
						any_dust_ = true
			if any_dust_:
				_fx_dust_on[key] = true
			else:
				_fx_dust_on.erase(key)
			# skid marks: a strip of quads on the road while the wheel slides
			if _skid_mm != null and a > 0.15 and dust == 0.0:
				if _fx_last_mark.has(key):
					var p0: Vector3 = _fx_last_mark[key]
					var d := contact - p0
					var ln := d.length()
					if ln > 0.25 and ln < 4.0:
						var dirv := d / ln
						var side := up.cross(dirv).normalized()
						var xf := Transform3D(Basis(dirv * ln, up, side * 0.22), (p0 + contact) * 0.5 + up * 0.02)
						_skid_mm.set_instance_transform(_skid_next, xf)
						_skid_mm.set_instance_color(_skid_next, Color(1, 1, 1, 0.35 + 0.4 * a))
						_skid_next = (_skid_next + 1) % SKID_MAX
						_skid_mm.visible_instance_count = mini(_skid_mm.visible_instance_count + 1, SKID_MAX)
						_fx_last_mark[key] = contact
					elif ln >= 4.0:
						_fx_last_mark[key] = contact
				else:
					_fx_last_mark[key] = contact
			else:
				_fx_last_mark.erase(key)


# (2026-12-05, the user: "the wheels still move further than the cars and clip through them"; measured with
# FM3_WHEEL_REL=1: in the body's frame the streamed wheels slide along the car by ~2.9 ms x its speed, 6 cm at 21 m/s,
# 9.6 cm at 33 m/s: the wheel matrices are from another moment than the body's) Each wheel keeps its place along and
# across the car from attach time; its height (the suspension), steering and camber stay as streamed.
# FM3_WHEEL_PIN=0: as streamed.
func _pin_wheels(moves: Dictionary, wmoves: Dictionary) -> void:
	for car in wmoves:
		if not moves.has(car) or not _car_inv.has(car) or not _wheel_inv.has(car):
			continue
		var a0 := (_car_inv[car] as Transform3D).affine_inverse()
		var an := (moves[car] as Transform3D) * a0
		var an_inv := an.affine_inverse()
		var a0_inv := a0.affine_inverse()
		var ws: Array = wmoves[car]
		for k in ws.size():
			var w := ws[k] as Transform3D
			var c0 := (_wheel_inv[car][k] as Transform3D).affine_inverse().origin
			var ln := an_inv * (w * c0)  # (the wheel's centre now, in the body's frame)
			var l0 := a0_inv * c0  # (at attach time)
			var lp := Vector3(l0.x, ln.y, l0.z)
			w.origin += an * lp - w * c0
			ws[k] = w


var _hub := {}  # car -> [the 4 wheels' centres at attach time]
var _hub_miss := {}  # car -> _parts_gen when it had no wheel parts
var _wheel_rel_ms := 0
var _spun := {}  # car -> its 4 wheels' moves with the spin (stage B; the brake calipers stay on wmoves)


func _wheel_hub(car, k: int, fallback: Vector3) -> Vector3:
	if not _hub.has(car) and int(_hub_miss.get(car, -1)) == _parts_gen:
		return fallback  # (no wheel parts at the last look and the parts unchanged since: see below)
	if not _hub.has(car):
		var hs := []
		for kk in 4:
			var lo := Vector3(INF, INF, INF)
			var hi := -lo
			for part in _car_parts:
				if part[1] != car or int(part[3]) != kk or not (part[0] is MeshInstance3D) or not String((part[0] as Node).name).begins_with("wheel_"):
					continue
				var m := part[0] as MeshInstance3D
				if m.mesh == null:
					continue
				var bb := (part[2] as Transform3D) * m.mesh.get_aabb()
				lo = lo.min(bb.position)
				hi = hi.max(bb.end)
			hs.append((lo + hi) * 0.5 if lo.x < INF else null)
		if hs.count(null) == 4:
			# (its wheel parts not attached yet, or none at all: a car with no library model, e.g. the DLC Volvo 242. Not
			# remembered before 2026-12-06: such a car scanned every part 16 times a frame, 1.1 ms of the live triple
			# frame in the races it was in; now looked at again only when the parts change)
			_hub_miss[car] = _parts_gen
			return fallback
		_hub[car] = hs
		var o0 := (_wheel_inv[car][0] as Transform3D).affine_inverse().origin
		if hs[0] != null:
			print("world_view: car %08X wheel hubs: wheel 0's meshes' centre %.3f m from its matrix's origin" % [car, (hs[0] as Vector3).distance_to(o0)])
	var h = (_hub[car] as Array)[k]
	return h if h != null else fallback


# (2026-12-08) In C++ with our build (FM3Live.spin_wheels, the same steps, its turn state kept there): ~0.05 ms a frame of
# GDScript (a matrix inverse and an axle search per wheel). FM3_SPIN_VERIFY=1: both, the largest difference printed.
var _spin_hubs := {}  # car -> [had hub, [4 hubs]] (the wheel meshes' centres, _wheel_hub)
var _spin_verify_ms := 0
var _spin_verify_max := 0.0


func _spin_wheels(moves: Dictionary, wmoves: Dictionary) -> void:
	var nat_ = _fm3_live()
	if nat_ != null and nat_.has_method("spin_wheels"):
		for car in wmoves:
			if not _wheel_inv.has(car):
				continue
			var e_ = _spin_hubs.get(car)
			if e_ == null or bool(e_[0]) != _hub.has(car) or not is_same(e_[2], _wheel_inv[car]):
				var hs_ := []
				for k_ in 4:
					hs_.append(_wheel_hub(car, k_, (_wheel_inv[car][k_] as Transform3D).affine_inverse().origin))
				_spin_hubs[car] = [_hub.has(car), hs_, _wheel_inv[car]]
		var hubs_ := {}
		for car in _spin_hubs:
			hubs_[car] = _spin_hubs[car][1]
		var r_: Dictionary = nat_.call("spin_wheels", moves, wmoves, _car_inv, _wheel_inv, hubs_, WHEEL_RADIUS)
		if _ev("FM3_SPIN_VERIFY") != "1":
			_spun = r_
			return
		_spin_wheels_gd(moves, wmoves)
		for car in r_:
			if not _spun.has(car):
				_spin_verify_max = INF
				continue
			for k_ in (r_[car] as Array).size():
				var a_ := r_[car][k_] as Transform3D
				var b_ := _spun[car][k_] as Transform3D
				_spin_verify_max = maxf(_spin_verify_max, maxf((a_.origin - b_.origin).length(), (a_.basis.x - b_.basis.x).length() + (a_.basis.y - b_.basis.y).length() + (a_.basis.z - b_.basis.z).length()))
		if Time.get_ticks_msec() - _spin_verify_ms > 5000:
			_spin_verify_ms = Time.get_ticks_msec()
			print("world_view: spin verify: %d cars, largest difference C++ vs GDScript %.9f (%d / %d cars)" % [r_.size(), _spin_verify_max, r_.size(), _spun.size()])
			_spin_verify_max = 0.0
		_spun = r_
		return
	_spin_wheels_gd(moves, wmoves)


func _spin_wheels_gd(moves: Dictionary, wmoves: Dictionary) -> void:
	var now := Time.get_ticks_msec()
	for car in wmoves:
		if not moves.has(car):
			continue
		# (moves / wmoves are moves from the car's / wheel's pose when it was attached, not poses: their positions come from
		# those attach-time poses, as in _update_live_cars)
		var body := moves[car] as Transform3D
		if not _car_inv.has(car) or not _wheel_inv.has(car):
			continue
		var o := body * ((_car_inv[car] as Transform3D).affine_inverse().origin)
		var angle := float(_spin_angle.get(car, 0.0))
		var axis := Vector3.ZERO
		if _spin_prev.has(car):
			var d: Vector3 = o - (_spin_prev[car][0] as Vector3)
			var up := body.basis.y.normalized()
			d -= up * d.dot(up)
			var dist := d.length()
			if dist > 1e-4 and dist < 10.0:
				axis = up.cross(d / dist).normalized()
				angle = fmod(angle + dist / WHEEL_RADIUS, TAU)
				_spin_angle[car] = angle
				_spin_prev[car + 0x100000000] = axis  # (the last axis: kept while the car stands)
		_spin_prev[car] = [o, now]
		if axis == Vector3.ZERO:
			if not _spin_prev.has(car + 0x100000000):
				continue
			axis = _spin_prev[car + 0x100000000]
		var ws: Array = (wmoves[car] as Array).duplicate()  # (the spun moves, _spun: the calipers keep the unspun ones)
		_spun[car] = ws
		# (2026-12-05, the user: "wheels sideways as if they had an absurd camber, the camber angle rotating with them"):
		# the spin was applied in world space after the wheel's pose (steering, camber, suspension), about the car's
		# straight axle: a steered / cambered wheel tumbled about the wrong axis. Now the spin comes first, in the wheel's
		# pose at attach time, about its own axle there (the travel axle taken back into that frame), then its pose now.
		# (2026-12-05, second try, the user's screenshot: right-side wheels turned ~90 degrees: the travel axle taken back
		# through the car's move is not the wheel's attach frame. Now the wheel's own axle: of its attach-time matrix's
		# three axes the one most along the travel axle (taken back through the wheel's own move), signed to match)
		for k in ws.size():
			var w := ws[k] as Transform3D
			var pose0 := (_wheel_inv[car][k] as Transform3D).affine_inverse()  # (the wheel's pose at attach time)
			var ref := (w.basis.inverse() * axis).normalized()
			var axle0 := Vector3.ZERO
			var best := -1.0
			for col in [pose0.basis.x, pose0.basis.y, pose0.basis.z]:
				var cn := (col as Vector3).normalized()
				var dt := cn.dot(ref)
				if absf(dt) > best:
					best = absf(dt)
					axle0 = cn if dt >= 0.0 else -cn
			# (the hub: the wheel's meshes' centre at attach time, not its matrix's origin, which need not be the hub:
			# spun about another point the wheel swung out of the arch, "the wheels move further than the cars and clip
			# through them", 2026-12-05)
			var c0 := _wheel_hub(car, k, pose0.origin)
			var r := Transform3D(Basis(axle0, angle), Vector3.ZERO)
			ws[k] = w * Transform3D(Basis.IDENTITY, c0) * r * Transform3D(Basis.IDENTITY, -c0)


# The glTF's textures, compressed (see the loader): each material's base colour, metallic-roughness, occlusion (FM3's
# lightmaps, UV2), normal and emissive textures as Godot's glTF import binds them, from BC1 / BC3 ImageTextures.
func _bind_textures(state: GLTFState, gltf_path: String, compress := true) -> void:
	if _ev("FM3_NO_COMPRESS") != "":
		compress = false  # (tests: the game's textures without our second block compression; more video memory)
	var j = JSON.parse_string(FileAccess.get_file_as_string(gltf_path))
	if not (j is Dictionary):
		return
	var base := gltf_path.get_base_dir()
	var cache := {}
	var images: Array = j.get("images", [])
	var textures: Array = j.get("textures", [])
	var load_tex := func(info) -> Texture2D:
		if not (info is Dictionary):
			return null
		var ti := int(info.get("index", -1))
		if ti < 0 or ti >= textures.size():
			return null
		var ii := int(textures[ti].get("source", -1))
		if ii < 0 or ii >= images.size():
			return null
		var uri := String(images[ii].get("uri", ""))
		if uri == "":
			return null
		if not cache.has(uri):
			var img := _load_bct(base.path_join(uri.uri_decode()))
			if img != null:
				cache[uri] = ImageTexture.create_from_image(img)
				return cache[uri]
			img = Image.load_from_file(base.path_join(uri.uri_decode()))
			if img == null:
				cache[uri] = null
			else:
				if compress and img.get_width() >= 4 and img.get_height() >= 4 and img.get_width() % 4 == 0 and img.get_height() % 4 == 0:
					img.generate_mipmaps()
					# (the channels named: a picture that only uses red would become one-channel, which our engine shows as grey)
					img.compress_from_channels(Image.COMPRESS_S3TC, Image.USED_CHANNELS_RGBA if img.detect_alpha() != Image.ALPHA_NONE else Image.USED_CHANNELS_RGB)
				else:
					img.generate_mipmaps()
				cache[uri] = ImageTexture.create_from_image(img)
		return cache[uri]
	var mats := state.get_materials()
	var jm: Array = j.get("materials", [])
	for i in mini(mats.size(), jm.size()):
		var m := mats[i] as BaseMaterial3D
		if m == null:
			continue
		var d: Dictionary = jm[i]
		var pbr: Dictionary = d.get("pbrMetallicRoughness", {})
		var t: Texture2D = load_tex.call(pbr.get("baseColorTexture"))
		if t != null:
			m.albedo_texture = t
		t = load_tex.call(pbr.get("metallicRoughnessTexture"))
		if t != null:
			m.roughness_texture = t
			m.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_GREEN
			m.metallic_texture = t
			m.metallic_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_BLUE
		if d.has("occlusionTexture"):
			t = load_tex.call(d["occlusionTexture"])
			if t != null:
				m.ao_enabled = true
				m.ao_texture = t
				m.ao_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
				m.ao_on_uv2 = int(d["occlusionTexture"].get("texCoord", 0)) == 1
		if d.has("normalTexture"):
			t = load_tex.call(d["normalTexture"])
			if t != null:
				m.normal_enabled = true
				m.normal_texture = t
		if d.has("emissiveTexture"):
			t = load_tex.call(d["emissiveTexture"])
			if t != null:
				m.emission_enabled = true
				m.emission_texture = t


# One car mesh joins the live cars: it follows its car (wk -1) or wheel wk at <offset> (global = move * offset), with
# its speed blur, cockpit flag, needle, paint / glass materials (the player's live cube) and brake / reverse lights.
# A brake / reverse lamp's glow colour: the default red / warm white, times the car's own BrakeColor / ReverseLightColor
# over the default's (_lamp_settings; 75 different brake colours, 2.6 .. 15 against 3.6 / lod0 7). Above 1 it is HDR
# (emission, so the glow follows the game's brightness ratios); FM3_LAMP_GLOW_MAX caps it (default 4).
func _lamp_glow(nm: String, kind: String) -> Vector3:
	var c := Vector3(1.0, 0.0, 0.0) if kind == "brake" else Vector3(1.0, 1.0, 0.95)
	var g = _lamp_settings(nm).get("glow")
	if g is Array and g.size() >= 3:
		var cap := float(_ev("FM3_LAMP_GLOW_MAX")) if _ev("FM3_LAMP_GLOW_MAX") != "" else 4.0
		var gv := Vector3(float(g[0]), float(g[1]), float(g[2]))
		gv = gv * minf(1.0, cap / maxf(gv.x, 1e-3))
		c = gv if kind == "brake" else gv * c
	return c


var _logo_shader: Shader


# The cockpit's digital dash (MENUS.md "Digital dashboards", 2026-12-18): the car's Anark dash scene
# (out/dashes/scenes/dash_<car>.json, tools/fm3_anark.py --export-dashes) drawn into a 512 x 288 SubViewport
# (menus/anark_dash.gd), shown by the cockpit's digital_gauge surface through its own UV0 (the game's in-car capture of
# the ARX-02a: its 14 vertices sample u 0.214-0.790, v 0.295-0.683, exactly the file's UV0). Fed each frame like the
# HUD. 113 cars have one. FM3_DASH=0: off.
var _dashes := {}  # car -> anark_dash node


func _dash_attach(m: MeshInstance3D, car) -> void:
	if _ev("FM3_DASH") == "0":
		return
	var nm := String(m.name)
	var a := nm.find("cockpit_")
	var b := nm.find("_cockpit_digital_gauge")
	if a < 0 or b <= a:
		return
	var media := nm.substr(a + 8, b - a - 8).to_lower()
	var root_ := ProjectSettings.globalize_path("res://").path_join("../out/dashes").simplify_path()
	if not _dashes.has(car):
		var d = load("res://menus/anark_dash.gd").create(root_.path_join("scenes/dash_%s.json" % media), root_.path_join("tex"))
		if d == null:
			return
		root.add_child(d)
		_dashes[car] = d
		print("world_view: car %s: its digital dash (dash_%s)" % [str(car), media])
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_texture = _dashes[car].texture()
	# (the game's dash pixel shader: the picture x c116.x (0.7) x c197.x (1.0), work/fir/dash-arx02a.fir draw 1235; the
	# LCD measured in-car (29, 152, 162) against ours unscaled (45, 206, 221): 0.73; FM3_DASH_K)
	var k_ := float(_ev("FM3_DASH_K")) if _ev("FM3_DASH_K") != "" else 0.7
	mat.albedo_color = Color(k_, k_, k_)
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	m.material_override = mat


func _dash_tick() -> void:
	for car in _dashes:
		var d = _dashes[car]
		if not is_instance_valid(d):
			continue
		var player: bool = car == _live_player
		# (only the player's dash is drawn: the others' cockpits are not seen; FM3_DASH_ALL=1 draws every one)
		var on := player or _ev("FM3_DASH_ALL") == "1"
		d.vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if on else SubViewport.UPDATE_DISABLED
		if not on:
			continue
		var spd: float = _player_speed if player and _player_speed >= 0.0 else float(_car_speed.get(car, 0.0))
		d.update(spd, _engine_rpm if player and _engine_rpm >= 0.0 else NEEDLE_IDLE_RPM,
				_engine_redline if _engine_redline > 0.0 else 8000.0, _player_gear if player else 0,
				_race_place if player else 0, _car_names.size(), maxi(_race_laps, 0), maxi(_lap_total, 1),
				_race_clock - _race_lap_start if _race_clock >= 0.0 and _race_laps >= 1 else -1.0, _race_last_lap, _race_best_lap)


func _register_part(m: MeshInstance3D, car, offset: Transform3D, wk: int, needle = null) -> void:
	_shade_val.erase(car)  # (its new part takes the car's track_shade on the next update)
	if String(m.name).contains("_cockpit_digital_gauge"):
		_dash_attach(m, car)
	if String(m.name).contains("_cockpit_mirror"):
		_add_mirror(m, car)
	if String(m.name).begins_with("cockpit_"):
		m.layers = COCKPIT_LAYER  # (not lit by the sun: FM3's cockpit has no directional light, SHCockpitDir 0)
		if m.has_meta("fm3_logo"):  # (the gloves' logo in the cabin's light, blended)
			var lb := StandardMaterial3D.new()
			lb.albedo_texture = m.get_meta("fm3_logo")
			var lg := _cockpit_material(lb)
			if _logo_shader == null:
				_logo_shader = Shader.new()
				_logo_shader.code = lg.shader.code.replace("//ALPHA\n", "ALPHA = t.a;\n")
			lg.shader = _logo_shader
			lg.set_shader_parameter("glove", 4)
			m.material_override = null
			m.set_surface_override_material(0, lg)
		for s_ in m.get_surface_override_material_count():
			var bm_ := m.get_surface_override_material(s_) as BaseMaterial3D
			if bm_ != null and bm_.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA and CABIN_SUN:
				m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF  # (the cockpit's glass: no shadow on the cabin)
			if bm_ != null and bm_.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA:
				var cm_ := _cockpit_material(bm_)
				if String(m.name).begins_with("cockpit_driver_"):
					_glove_material(cm_, String(m.name), m.mesh, s_)
				if String(m.name).contains("_cockpit_headliner") and _ev("FM3_HEADLINER_FLAT") != "0":
					# (the game's flat roof liner: fm3_cockpit.gdshader flat_prt; FM3_HEADLINER_FLAT=0 the textured one,
					# FM3_HEADLINER_COLOR=<grey> another colour)
					cm_.set_shader_parameter("flat_prt", true)
					if _ev("FM3_HEADLINER_COLOR") != "":
						var hc := float(_ev("FM3_HEADLINER_COLOR"))
						cm_.set_shader_parameter("flat_color", Vector3(hc, hc, hc))
				if not String(m.name).begins_with("cockpit_driver") and _ev("FM3_NOPRT_SUN") in ["1", "2"]:
					# (2026-12-04 night, opt-in: no visible part takes this path, the pictures were identical) the cabin's
					# parts without vertex light take the sun (fm3_cockpit_prt noprt_sun; FM3_NOPRT_SUN=1, =2 the wrapped n.l)
					cm_.set_shader_parameter("noprt_sun", 2 if _ev("FM3_NOPRT_SUN") == "2" else 1)
					if _ev("FM3_NOPRT_SUN_TS") != "":
						cm_.set_shader_parameter("noprt_ts", float(_ev("FM3_NOPRT_SUN_TS")))
				if String(m.name).begins_with("cockpit_driver"):
					cm_.set_shader_parameter("cull", int(_ev("FM3_DRIVER_CULL")) if _ev("FM3_DRIVER_CULL") != "" else 1)
				if _ev("FM3_COCKPIT_PLAIN_NOPRT") == "1" and not String(bm_.resource_name).contains("bump"):
					# (2026-12-04, a test: the plain cockpit plastics / leather / rubber read 0.45-0.6 of the game's in-car
					# (Sebring, cockpit ID render) where the bump-mapped plastic matches: those without the vertex transfer)
					cm_.set_shader_parameter("prt_on", false)
				if String(bm_.resource_name).contains("bump") and _ev("FM3_BUMP_NL") == "1":
					cm_.set_shader_parameter("bump_nl", true)  # (the bump parts' facing term, fm3_cockpit_prt)
				elif not String(m.name).begins_with("cockpit_driver") and _ev("FM3_PLAIN_NL") == "1":
					cm_.set_shader_parameter("bump_nl", true)  # (test: the plain parts too: 09716012 has the same term, pc254 0.65)
				if String(bm_.resource_name).contains("bump") and _ev("FM3_BUMP_MINSHADOW") == "1" and not CABIN_SUN:
					# (2026-12-04 late night) the bump-mapped cabin parts (their own pixel shaders, not 09716012) take the
					# sun at least at MinShadowValue 0.25 in the track's shade; the plain parts (09716012) do not (RoadAtlanta
					# in shade: plain plastic game 15, ours 16 without, 25 with). Opt-in, FM3_BUMP_MINSHADOW=1: the bump parts
					# closer per part (weighted error 173 -> 135) but RoadAtlanta's whole in-car frame 16.1 -> 16.3
					cm_.set_shader_parameter("min_shadow", 0.25)
				if COCKPIT_MODE == 6:
					_cabin_material(cm_, String(m.name), String(bm_.resource_name))
				m.set_surface_override_material(s_, cm_)
				if _ev("FM3_COCKPIT_ID") == "1":
					# (2026-12-04, a debug view: each cockpit surface one flat colour, logged "cockpit id <r g b>: <mesh>
					# surface <s> <material> <texture>", to find which part a pixel of the in-car picture is)
					var idm := StandardMaterial3D.new()
					idm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
					var n_ := _cockpit_ids
					_cockpit_ids += 1
					var col := Color8(n_ & 255, 40 + ((n_ >> 8) & 3) * 60, 200)  # (unique per part: run with FM3_NO_EXPOSURE=1 for exact colours)
					idm.albedo_color = col
					m.set_surface_override_material(s_, idm)
					print("cockpit id %d %d %d: %s surface %d %s %s" % [col.r8, col.g8, col.b8, m.name, s_, bm_.resource_name,
						bm_.albedo_texture.resource_path if bm_.albedo_texture != null else "-"])
	_parts_gen += 1
	_car_parts.append([m, car, offset, wk, _wheel_blur_kind(m) if wk >= 0 else -1,
		String(m.name).begins_with("cockpit_"), m.cast_shadow, needle if needle != null else _needles.get(String(m.name))])
	_cars_with_parts[car] = true
	for si2_ in m.get_surface_override_material_count():
		var sm2_ = m.get_surface_override_material(si2_)
		if sm2_ is ShaderMaterial and _car_mats.has(sm2_):
			if not _car_shader_mats.has(car):
				_car_shader_mats[car] = []
			_car_shader_mats[car].append(sm2_)
			# (a car attached after the player was chosen, e.g. its library model arriving a moment later: the
			# player switch in _update_live_cars had already run, so its paint reflected the static cube; 2026-11-25)
			if not _live_cube_cams.is_empty():
				(sm2_ as ShaderMaterial).set_shader_parameter("has_live", (car == _live_player and not _live_in_car) or _ai_live(sm2_))
				if _ai_live(sm2_):  # (the AI branch damps by StaticEnvLightmapDampner 0.5: AI paint 13.28 -> 13.10; FM3_AI_DAMP)
					(sm2_ as ShaderMaterial).set_shader_parameter("lm_dampen_live", 0.3 if car == _live_player else (float(_ev("FM3_AI_DAMP")) if _ev("FM3_AI_DAMP") != "" else 0.5))
	var nm_ := String(m.name)
	var kind_ := "brake" if nm_.contains("tail_light") or nm_.contains("brake_light") else ("reverse" if nm_.contains("reverse_light") else "")
	if nm_.contains("detail_glass_red") or nm_.contains("red_glass"):
		for si_ in m.get_surface_override_material_count():
			var gl_ = m.get_surface_override_material(si_)
			if gl_ is ShaderMaterial:
				if not _light_mats.has(car):
					_light_mats[car] = []
				_light_mats[car].append([gl_, "lens"])
				_lights_set.erase(car)  # (new lamp materials: applied again)
	if kind_ != "":
		for si_ in m.get_surface_override_material_count():
			var lm_ = m.get_surface_override_material(si_)
			if lm_ is ShaderMaterial and ((lm_ as ShaderMaterial).shader == LAMP_SHADER or (lm_ as ShaderMaterial).shader == LAMP_GAME_SHADER):
				(lm_ as ShaderMaterial).set_shader_parameter("glow_color", _lamp_glow(nm_, kind_))
				if not _light_mats.has(car):
					_light_mats[car] = []
				_light_mats[car].append([lm_, kind_ + "_lamp"])
				_lights_set.erase(car)  # (new lamp materials: applied again)
				continue
			if lm_ is BaseMaterial3D and (lm_ as BaseMaterial3D).albedo_texture != null:
				var bm_ := lm_ as BaseMaterial3D
				bm_.emission_enabled = true
				bm_.emission_texture = bm_.albedo_texture
				var gc_ := _lamp_glow(nm_, kind_)
				bm_.emission = Color(gc_.x, gc_.y, gc_.z)
				bm_.emission_energy_multiplier = 0.0
				if not _light_mats.has(car):
					_light_mats[car] = []
				_light_mats[car].append([bm_, kind_])
				_lights_set.erase(car)  # (new lamp materials: applied again)


# Cars the glTF does not hold (any track but the capture's grid, or a car not in it): built from the car library
# (tools/fm3_car_library.py: out/cars/<car>.gltf in its own car / wheel space), named by the game ("FM3N": media name,
# Combo_Colors colour, paint type), placed by its streamed matrices like the others.
# Streamed cars the scene lacks that have not had their library model yet (queued, or no FM3N name so far).
# A cockpit plain surface as fm3_cockpit.gdshader (FM3's cabin hemisphere light, no sun, no sky reflection).
func _cockpit_material(bm: BaseMaterial3D) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = load("res://viewer/fm3_cockpit_prt.gdshader" if COCKPIT_PRT else "res://viewer/fm3_cockpit.gdshader")
	if bm.albedo_texture != null:
		sm.set_shader_parameter("albedo_tex", bm.albedo_texture)
	sm.set_shader_parameter("albedo_color", _vec4(bm.albedo_color))
	sm.set_shader_parameter("use_vcol", bm.vertex_color_use_as_albedo and _ev("FM3_COCKPIT_VCOL") != "0")  # (=0: tests)
	# (the game's cockpit light from the vertices' SH transfer, fm3_cockpit.gdshader: opt-in, FM3_COCKPIT_PRT=1)
	sm.set_shader_parameter("prt_on", COCKPIT_PRT)
	if COCKPIT_PRT:
		sm.set_shader_parameter("mode", COCKPIT_MODE)
		if _ev("FM3_COCKPIT_TEX_K") != "":
			sm.set_shader_parameter("tex_k", float(_ev("FM3_COCKPIT_TEX_K")))
	sm.set_shader_parameter("sun_world", _sun_to)
	# (2026-11-30) the track's own cockpit light (<track>_track.json SHCockpit: TrackSettings SHCockpitTop / Bottom, the
	# sun's CockpitDirectionalScalar; the sun colour = the track's SHDir, as the cockpit pixel shaders' c179): the
	# shader's defaults are CrownJewel's (0.3 / 0 / 1.5 / 0.78); RoadAtlanta 0.4, SHDir 0.9
	var tj_ := _track_json()
	if tj_.has("SHCockpit") and tj_["SHCockpit"] is Dictionary and _ev("FM3_COCKPIT_TRACK_SH") != "0":
		var sc_: Dictionary = tj_["SHCockpit"]
		sm.set_shader_parameter("sh_top", _v3(sc_.get("top", [0.3, 0.3, 0.3])))
		sm.set_shader_parameter("sh_bottom", _v3(sc_.get("bottom", [0.0, 0.0, 0.0])))
		sm.set_shader_parameter("dir_scale", float(sc_.get("scalar", 1.5)))
		if sc_.has("dir") and _ev("FM3_COCKPIT_SHDIR") != "0":
			# (2026-12-12) the cockpit's third light (SHCockpitDir, fixed to the car): 8 tracks have one
			var an_: Array = sc_.get("angles", [0.0, 0.0])
			var th_ := deg_to_rad(float(an_[0]))
			var ph_ := deg_to_rad(float(an_[1]))
			sm.set_shader_parameter("sh_dir", _v3(sc_["dir"]))
			sm.set_shader_parameter("sh_dir_to", Vector3(sin(th_) * cos(ph_), -sin(ph_), cos(th_) * cos(ph_)))
		if tj_.has("SH") and tj_["SH"] is Dictionary and (tj_["SH"] as Dictionary).has("dir"):
			sm.set_shader_parameter("dir_color", _v3(tj_["SH"]["dir"]))
	if _ev("FM3_COCKPIT_PRT_DIR") != "":
		sm.set_shader_parameter("dir_scale", float(_ev("FM3_COCKPIT_PRT_DIR")))
	if _ev("FM3_COCKPIT_SUN_K") != "" and COCKPIT_PRT:
		sm.set_shader_parameter("sun_k", float(_ev("FM3_COCKPIT_SUN_K")))
	# (2026-12-04) the cabin's sun through the track lightmap's gate only, not Godot's shadow map (in it the track's
	# buildings shade our cabin where the game's, gated by its track lightmap, is sunlit): in-car Sebring 17.7 -> 15.0,
	# RoadAtlanta 17.8 -> 15.7, CrownJewel 19.4 -> 17.8. FM3_COCKPIT_NO_ATT=0: the shadow map as before
	sm.set_shader_parameter("no_att", _ev("FM3_COCKPIT_NO_ATT") != "0" and not CABIN_SUN)
	if CABIN_SUN:
		sm.set_shader_parameter("min_shadow", 0.25)  # (with the shadow map: the game's min(shadow, max(gate, 0.25)))
	if _ev("FM3_COCKPIT_MINSHADOW") != "":
		sm.set_shader_parameter("min_shadow", float(_ev("FM3_COCKPIT_MINSHADOW")))  # (0 = the gate alone)
	if _ev("FM3_CABIN_DBG") != "":
		sm.set_shader_parameter("dbg", int(_ev("FM3_CABIN_DBG")))
	if _ev("FM3_PRT_SUN_LIN") != "":
		sm.set_shader_parameter("prt_sun_lin", float(_ev("FM3_PRT_SUN_LIN")))
	if _ev("FM3_COCKPIT_PRT_K") != "":
		sm.set_shader_parameter("prt_k", float(_ev("FM3_COCKPIT_PRT_K")))
	sm.set_shader_parameter("gain", float(_ev("FM3_COCKPIT_GAIN")) if _ev("FM3_COCKPIT_GAIN") != "" else COCKPIT_GAIN)  # (FM3_COCKPIT_GAIN: tests)
	if bm.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
		sm.set_shader_parameter("alpha_cut", bm.alpha_scissor_threshold)
	return sm


# The sun in the cabin, as the game (2026-12-12; STATIC-WORLD.md "The sun in the cabin"): the cabin's own shadow map
# (FM3Cabin, engine/modules/fm3live: the cockpit's parts but the steering wheel, the needles and the glass, along the sun,
# in a sphere around the car's origin) and each material's ShaderSettings values (out/cars/cabin.json, tools/fm3_cabin.py),
# read by fm3_cockpit_prt.gdshader mode 6. Drawn again only when the sun has turned in the car. FM3_CABIN=0: the old
# light (mode 3); FM3_CABIN_MAP=0: without the shadow map.
var _cabin = null
var _cabin_tex: Texture2DRD = null
var _cabin_json_ = null
var _cabin_key := []
var _cabin_sun := Vector3.ZERO
var _cabin_r := 1.3
var _cabin_m := Transform3D()  # (car space -> the map's x, y and depth, 0 .. 1)


func _cabin_data() -> Dictionary:
	if _cabin_json_ == null:
		var f := ProjectSettings.globalize_path("res://").path_join("../out/cars/cabin.json").simplify_path()
		var j = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else null
		_cabin_json_ = j if j is Dictionary else {}
	return _cabin_json_


func _cabin_have() -> bool:
	return _ev("FM3_CABIN") != "0" and ClassDB.class_exists("FM3Cabin") and not _cabin_data().is_empty()


func _has_transfer(mesh: Mesh, s: int) -> bool:
	return (mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_COLOR) != 0 and (mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_TEX_UV2) != 0


func _cabin_car(node: String) -> Dictionary:
	return _cabin_data().get("cars", {}).get(node.trim_prefix("cockpit_").get_slice("_cockpit_", 0), {})


var _cabin_nrms := {}


# The first-person arms with the game's own materials (2026-12-13; fm3_cockpit_prt.gdshader glove, maps from tools/fm3_driver_maps.py):
# only arms that carry their two UVs. FM3_GLOVES=0: the flat colours as before.
func _glove_material(sm: ShaderMaterial, node: String, mesh: Mesh, s: int) -> void:
	var k := 1 if node.contains("_dark") else (2 if node.contains("_grey_a") else (3 if node.contains("_red") else 0))
	if k == 0 or _ev("FM3_GLOVES") == "0" or not COCKPIT_PRT or (mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_TEX_UV2) == 0:
		return
	var d := ProjectSettings.globalize_path("res://").path_join("../out/cars/driver_fp").simplify_path()
	var a := _cabin_nrm(d.path_join("arms.png"))
	var b := _cabin_nrm(d.path_join(["fabric.png", "suede.png", "piping.png"][k - 1]))
	if a == null or b == null:
		return
	sm.set_shader_parameter("nrm_tex", a)
	sm.set_shader_parameter("nrm_b", b)
	sm.set_shader_parameter("glove", k)


func _cabin_nrm(f: String) -> Texture2D:  # (tools/fm3_car_bump.py's pictures)
	if not _cabin_nrms.has(f):
		var im := Image.load_from_file(f) if FileAccess.file_exists(f) else null
		if im != null:
			im.generate_mipmaps()
		_cabin_nrms[f] = ImageTexture.create_from_image(im) if im != null else null
	return _cabin_nrms[f]


func _cabin_material(sm: ShaderMaterial, node: String, res: String) -> void:
	var mat := res.replace("_interior_lod0", "").replace("_nodamage_lod0", "")
	var v: Dictionary = (_cabin_data().get("materials", {}).get(mat, {}) as Dictionary).duplicate()
	v.merge(_cabin_car(node).get("m", {}).get(mat, {}), true)
	var kind := 0
	if mat.begins_with("cockpit_bump"):
		kind = 1
	elif mat.begins_with("cockpit_gauge") or mat == "cockpit_plastic":
		kind = 2
	elif mat == "cockpit_mottled":
		kind = 4
	elif mat == "cockpit_headliner":
		kind = 3
		var hc := float(v.get("hc", 0.24))
		if _ev("FM3_HEADLINER_COLOR") == "":
			sm.set_shader_parameter("flat_color", Vector3(hc, hc, hc))
	sm.set_shader_parameter("kind", kind)
	sm.set_shader_parameter("ms", float(v.get("ms", 0.25)))
	if _ev("FM3_CABIN_SPEC") != "0":
		sm.set_shader_parameter("spec", Vector4(float(v.get("a1", 0.0)), maxf(float(v.get("p1", 1.0)), 0.01), float(v.get("a2", 0.0)), maxf(float(v.get("p2", 1.0)), 0.01)))
	if kind == 1 and _ev("FM3_CABIN_BUMP") != "0":
		var map_: String = {"cockpit_bump_stitching": "stitches"}.get(mat, mat.trim_prefix("cockpit_bump_"))
		var car_ := node.trim_prefix("cockpit_").get_slice("_cockpit_", 0)
		var dir_ := ProjectSettings.globalize_path("res://").path_join("../out/cars").simplify_path()
		var nt_ := _cabin_nrm(dir_.path_join("%s_tex/nrm_%s.png" % [car_, map_]))
		if nt_ == null:
			nt_ = _cabin_nrm(dir_.path_join("nrm/%s.png" % map_))
		if nt_ != null:
			sm.set_shader_parameter("nrm_tex", nt_)
			sm.set_shader_parameter("bump", Vector4(float(v.get("ns", 1.0)), float(v.get("bs", 0.2)), float(v.get("bb", -1.0)), 1.0))
	sm.set_shader_parameter("gauge", Vector3(float(v.get("md", 0.0)), float(v.get("ud", 0.0)), float(v.get("em", v.get("ps", 1.0)))))


func _cabin_update(moves: Dictionary, player, in_car: bool) -> void:
	if COCKPIT_MODE != 6 or _ev("FM3_CABIN_MAP") == "0":
		return
	if not in_car or not moves.has(player) or not _car_inv.has(player) or _lib_attaching:
		return
	if _cabin == null:
		_cabin = ClassDB.instantiate("FM3Cabin")
		if not _cabin.setup(ProjectSettings.globalize_path("res://static"), int(_ev("FM3_CABIN_SIZE")) if _ev("FM3_CABIN_SIZE") != "" else 1024):
			print("world_view: the cabin's shadow map: ", _cabin.get_error())
			_cabin = false
			return
		_cabin.set_cull(int(_ev("FM3_CABIN_CULL")) if _ev("FM3_CABIN_CULL") != "" else 0)
		_cabin_tex = Texture2DRD.new()
		_cabin_tex.texture_rd_rid = _cabin.get_texture()
		RenderingServer.global_shader_parameter_set("fm3_cabin_map", _cabin_tex)
	if not _cabin:
		return
	if _cabin_key.is_empty() or _cabin_key[0] != player or _cabin_key[1] != _parts_gen:
		var same: bool = not _cabin_key.is_empty() and _cabin_key[0] == player
		var mine := []
		for part in _car_parts:
			var nm := String((part[0] as Node).name)
			if int(part[1]) == int(player) and bool(part[5]) and not nm.contains("-") and not nm.begins_with("cockpit_driver") \
					and not nm.contains("window") and not nm.contains("mirrorMiddle") and (not nm.contains("glass") or nm.contains("black_glass")):
				mine.append(part)
		var n_: int = mine.size()
		if not same or _cabin_key[2] != n_:
			var ve := PackedVector3Array()
			var ix := PackedInt32Array()
			for part in mine:
				var mesh := (part[0] as MeshInstance3D).mesh
				_cabin_r = float(_cabin_car(String((part[0] as Node).name)).get("r", _cabin_r))
				var xf: Transform3D = (_car_inv[player] as Transform3D) * (part[2] as Transform3D)
				for s in (mesh.get_surface_count() if mesh != null else 0):
					var arr := _surface_arrays(mesh, s)
					var pv: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
					var pi = arr[Mesh.ARRAY_INDEX]
					if pi == null or (pi as PackedInt32Array).is_empty():
						continue
					# (only the vertices its triangles use: a library mesh carries its whole part's vertices)
					var at := {}
					for i in (pi as PackedInt32Array):
						if not at.has(i):
							at[i] = ve.size()
							ve.append(xf * pv[i])
						ix.append(at[i])
			_cabin.set_part(0, ve, ix)
			_cabin_sun = Vector3.ZERO
			print("world_view: the cabin's shadow map: %d parts, %d triangles, radius %.3f m" % [n_, ix.size() / 3, _cabin_r])
		_cabin_key = [player, _parts_gen, n_]
	var c: Transform3D = (moves[player] as Transform3D) * (_car_inv[player] as Transform3D).affine_inverse()
	var s: Vector3 = (c.basis.inverse() * _sun_to).normalized()
	if s.dot(_cabin_sun) < 0.999998:  # (0.11 degrees)
		_cabin_sun = s
		var rt := (-s).cross(Vector3.UP).normalized()
		var up := rt.cross(-s)
		var k := 1.0 / _cabin_r
		# (rows: right / r, up / r, along the light / 2r + 0.5)
		var t := Transform3D(Basis(Vector3(rt.x * k, up.x * k, -s.x * k * 0.5), Vector3(rt.y * k, up.y * k, -s.y * k * 0.5), Vector3(rt.z * k, up.z * k, -s.z * k * 0.5)), Vector3(0, 0, 0.5))
		_cabin.render([t])
		_cabin_m = Transform3D(Basis.from_scale(Vector3(0.5, 0.5, 1.0)), Vector3(0.5, 0.5, 0.0)) * t
	RenderingServer.global_shader_parameter_set("fm3_cabin_m", Projection(_cabin_m * c.affine_inverse()))


func _add_mirror(m: MeshInstance3D, car) -> void:
	var arr = _surface_arrays(m.mesh, 0)
	var pall: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	# (only the vertices its triangles use: a library mesh carries its whole part's vertex buffer, the CR-X's middle
	# mirror 23,687 vertices over the cabin)
	var p := PackedVector3Array()
	var idx = arr[Mesh.ARRAY_INDEX]
	if idx != null and (idx as PackedInt32Array).size() > 0:
		var seen := {}
		for i_ in (idx as PackedInt32Array):
			if not seen.has(i_):
				seen[i_] = true
				p.append(pall[i_])
	else:
		p = pall
	if p.size() < 3:
		return
	var c := Vector3.ZERO
	for v in p:
		c += v
	c /= p.size()
	# the plane's normal: the direction of least spread (the smallest eigenvector of the covariance, by power iteration
	# on its inverse's stand-in: the cross of the two widest directions)
	var far_ := p[0]
	for v in p:
		if v.distance_to(c) > far_.distance_to(c):
			far_ = v
	var a := (far_ - c).normalized()
	var best := Vector3.ZERO
	for v in p:
		var w := (v - c) - a * (v - c).dot(a)
		if w.length() > best.length():
			best = w
	var n := a.cross(best.normalized()).normalized()
	var r := 0.0
	var bn := best.normalized()
	var hw := 0.0
	var hh := 0.0
	for v in p:
		r = maxf(r, v.distance_to(c))
		hw = maxf(hw, absf((v - c).dot(a)))
		hh = maxf(hh, absf((v - c).dot(bn)))
	var mat := ShaderMaterial.new()
	mat.shader = load("res://viewer/fm3_mirror.gdshader")
	for s in m.mesh.get_surface_count():
		m.set_surface_override_material(s, mat)
	_mirrors.append({"mesh": m, "car": car, "centre": c, "normal": n, "radius": r, "hw": hw, "hh": maxf(hh, 0.01), "short": bn, "mat": mat, "vp": null, "cam": null})


# Each frame: the player's mirrors while in-car (the driver's eye = the drawn camera, reflected in each mirror's plane;
# near plane at the mirror so the dash in front of a reflected eye is cut away); other mirrors stop rendering.
# FM3's rear-view mirror at the top of the screen in the hood and bumper views (2026-12-16; the frozen Sebring bumper view: a panel 0.57 x 0.151
# of the screen's height, its top 0.047 down, centred): a rear camera above the view's eye, level, looking back, its picture on a quad
# in front of the middle screen's camera (fm3_hud_mirror.gdshader). FM3_HUD_MIRROR=0: none; H hides it with the HUD.
const HUD_MIRROR := Vector3(0.57, 0.151, 0.047)  # (width, height, top: fractions of the screen's height)
const HUD_MIRROR_FOV := 17.0  # (vertical)
var _hm_vp: SubViewport = null
var _hm_cam: Camera3D = null
var _hm_quad: MeshInstance3D = null
var _hm_mat: ShaderMaterial = null
var _hm_player_c := Vector3.INF  # (the player car's centre: the rear camera sees past it)


func _update_hud_mirror(in_car: bool, eye: Transform3D) -> void:
	var cam: Camera3D = (_screens[1]["camera"] if _screens.size() == 3 else _cam)
	# (the game shows it in its hood and bumper views alone, 2026-12-16: none in the chase view, Silverstone)
	var vt_ := _live_vtable if _live_vtable != 0 else _dir_vtable
	var kind_ := _game_cam_mode if _game_cam_mode != "" else ("hood" if vt_ == 0x82001FF4 else ("bumper" if vt_ == 0x82001F7C else ""))
	var on := not in_car and (kind_ == "hood" or kind_ == "bumper") and _mirrors_on and cam != null and _ev("FM3_HUD_MIRROR") != "0" \
			and (_hud == null or _hud.visible)
	if not on:
		if _hm_vp != null and _hm_vp.render_target_update_mode != SubViewport.UPDATE_DISABLED:
			_hm_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			_hm_quad.visible = false
		return
	var h := float(cam.get_viewport().get_visible_rect().size.y)
	var w := float(cam.get_viewport().get_visible_rect().size.x)
	var size := Vector2i(maxi(int(HUD_MIRROR.x * h), 64), maxi(int(HUD_MIRROR.y * h), 16))
	if _hm_vp == null:
		_hm_vp = SubViewport.new()
		_hm_vp.positional_shadow_atlas_size = 0
		_hm_vp.msaa_3d = {"0": Viewport.MSAA_DISABLED, "2": Viewport.MSAA_2X}.get(_ev("FM3_MIRROR_MSAA"), Viewport.MSAA_4X)
		_hm_vp.mesh_lod_threshold = 4.0
		_hm_cam = Camera3D.new()
		_hm_cam.cull_mask = 0xFFFFF & ~COCKPIT_LAYER & ~MERGE_CUBE_LAYER & ~HUD_MIRROR_LAYER
		_hm_cam.add_to_group("fm3_side_view")
		if _sun_layers_on:
			_hm_cam.cull_mask = (_hm_cam.cull_mask & ~SUN_MAIN_LAYER) | SUN_AUX_LAYER
		_hm_cam.far = _mirror_far()
		_hm_cam.near = 0.3
		_hm_cam.keep_aspect = Camera3D.KEEP_HEIGHT
		_hm_vp.add_child(_hm_cam)
		root.add_child(_hm_vp)
		_hm_mat = ShaderMaterial.new()
		_hm_mat.shader = load("res://viewer/fm3_hud_mirror.gdshader")
		_hm_mat.render_priority = 100
		_hm_mat.set_shader_parameter("view_tex", _hm_vp.get_texture())
		_hm_mat.set_shader_parameter("tint", float(_ev("FM3_MIRROR_TINT")) if _ev("FM3_MIRROR_TINT") != "" else MIRROR_GAME_TINT)
		_hm_quad = MeshInstance3D.new()
		var qm := QuadMesh.new()
		qm.size = Vector2(1.0, 1.0)
		_hm_quad.mesh = qm
		_hm_quad.material_override = _hm_mat
		_hm_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_hm_quad.layers = HUD_MIRROR_LAYER  # (not in the mirrors', the cube's or the exposure meter's views)
		_hm_quad.extra_cull_margin = 16384.0
		print("world_view: HUD rear-view mirror on (%d x %d)" % [size.x, size.y])
	if _hm_vp.size != size:
		_hm_vp.size = size
		_hm_mat.set_shader_parameter("px", Vector2(size))
		_hm_mat.set_shader_parameter("radius", 0.0075 * h)
	if _hm_quad.get_parent() != cam:
		if _hm_quad.get_parent() != null:
			_hm_quad.get_parent().remove_child(_hm_quad)
		cam.add_child(_hm_quad)
	_hm_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_hm_quad.visible = true
	_hm_cam.fov = float(_ev("FM3_HUD_MIRROR_FOV")) if _ev("FM3_HUD_MIRROR_FOV") != "" else HUD_MIRROR_FOV
	# the panel at 0.5 m in front of the camera, in its own space (it moves with it)
	var top := HUD_MIRROR.z * h
	var tl := cam.project_position(Vector2(0.5 * w - 0.5 * HUD_MIRROR.x * h, top), 0.5)
	var br := cam.project_position(Vector2(0.5 * w + 0.5 * HUD_MIRROR.x * h, top + HUD_MIRROR.y * h), 0.5)
	var inv := cam.global_transform.affine_inverse()
	var a := inv * tl
	var b := inv * br
	_hm_quad.transform = Transform3D(Basis.from_scale(Vector3(b.x - a.x, a.y - b.y, 1.0)), Vector3(0.5 * (a.x + b.x), 0.5 * (a.y + b.y), a.z))
	# the rear camera: 0.25 m above the eye, level, looking back
	var back := eye.basis.z
	back.y = 0.0
	if back.length() < 0.01:
		return
	# (2026-12-16, the Sebring bumper view against the game's: far things the same size at a vertical field of 17 degrees, the car behind
	# 1.26 x larger, the horizon 46 % down: the game's camera stands over the car's middle, level. Here: 1.1 m over the player car's centre,
	# 0.5 degrees down, the near plane past its tail (2.4 m behind the centre); without the car's centre, over the eye)
	var bn := back.normalized()
	var up_ := float(_ev("FM3_HUD_MIRROR_UP")) if _ev("FM3_HUD_MIRROR_UP") != "" else 1.1
	var o := (_hm_player_c + Vector3.UP * up_) if _hm_player_c != Vector3.INF else eye.origin + Vector3.UP * 0.25
	_hm_cam.near = 0.3 if _hm_player_c == Vector3.INF else 2.7
	var pt := deg_to_rad(float(_ev("FM3_HUD_MIRROR_PITCH")) if _ev("FM3_HUD_MIRROR_PITCH") != "" else -0.5)
	_hm_cam.global_transform = Transform3D(Basis(), o).looking_at(o + bn * cos(pt) + Vector3.UP * sin(pt), Vector3.UP)


func _update_mirrors(player, in_car: bool, eye: Transform3D) -> void:
	_update_hud_mirror(in_car, eye)
	if _ev("FM3_MIRROR_GAME") != "0":
		_update_mirrors_game(player, in_car, eye)
		return
	_mirror_turn += 1
	var nth := 0
	for mr in _mirrors:
		var on: bool = _mirrors_on and in_car and mr["car"] == player and (mr["mesh"] as Node3D).visible
		if not on:
			if mr["vp"] != null and (mr["vp"] as SubViewport).render_target_update_mode != SubViewport.UPDATE_DISABLED:
				(mr["vp"] as SubViewport).render_target_update_mode = SubViewport.UPDATE_DISABLED
				(mr["mat"] as ShaderMaterial).set_shader_parameter("active", false)
			continue
		if mr["vp"] == null:
			var vp := SubViewport.new()
			vp.size = Vector2i(MIRROR_SIZE.x, clampi(int(MIRROR_SIZE.x * float(mr["hh"]) / maxf(float(mr["hw"]), 0.01)), 32, MIRROR_SIZE.x))
			vp.positional_shadow_atlas_size = 0
			# (2026-12-14: 4x, the chain-link fences came out as dots without)  FM3_MIRROR_MSAA=0|2|4
			vp.msaa_3d = {"0": Viewport.MSAA_DISABLED, "2": Viewport.MSAA_2X}.get(_ev("FM3_MIRROR_MSAA"), Viewport.MSAA_4X)
			vp.mesh_lod_threshold = 4.0
			var c3 := Camera3D.new()
			c3.cull_mask = 0xFFFFF & ~COCKPIT_LAYER & ~MERGE_CUBE_LAYER & ~HUD_MIRROR_LAYER  # (not the cube's merged meshes, TRACK-MERGE.md)
			c3.add_to_group("fm3_side_view")  # (the shadowless sun, _sun_layers)
			if _sun_layers_on:
				c3.cull_mask = (c3.cull_mask & ~SUN_MAIN_LAYER) | SUN_AUX_LAYER
			c3.far = _mirror_far()
			vp.add_child(c3)
			root.add_child(vp)
			mr["vp"] = vp
			mr["cam"] = c3
			(mr["mat"] as ShaderMaterial).set_shader_parameter("view_tex", vp.get_texture())
		var vp2: SubViewport = mr["vp"]
		# one mirror re-rendered a frame, in turn (the others keep their picture): three mirrors every frame cost the
		# in-car view 21% (33 -> 26 fps, capture-free CrownJewel); FM3 has a half-rate mirror option for the same reason
		vp2.render_target_update_mode = SubViewport.UPDATE_ONCE if (nth % 3) == (_mirror_turn % 3) or not mr.get("drawn", false) else SubViewport.UPDATE_DISABLED
		mr["drawn"] = true
		nth += 1
		var gt := (mr["mesh"] as Node3D).global_transform
		var c := gt * (mr["centre"] as Vector3)
		var n := (gt.basis * (mr["normal"] as Vector3)).normalized()
		var e := eye.origin
		var e2 := e - n * (2.0 * (e - c).dot(n))
		var d := e2.distance_to(c)
		var cam3: Camera3D = mr["cam"]
		var car_up := gt.basis.y.normalized()  # (cockpit meshes are placed with the car's transform)
		# The lookup camera: from the reflected eye at the glass, framing its rectangle (half height hh, the viewport's
		# aspect = its half width / half height), up along its short side: the whole picture lands on the glass.
		var up := (gt.basis * (mr["short"] as Vector3)).normalized()
		if up.dot(car_up) < 0.0:
			up = -up
		cam3.global_transform = Transform3D(Basis(), e2).looking_at(c, up)
		cam3.fov = clampf(rad_to_deg(2.0 * atan(float(mr["hh"]) * 1.05 / maxf(d, 0.05))), 2.0, 120.0)
		var vpm := cam3.get_camera_projection() * Projection(cam3.global_transform.affine_inverse())
		(mr["mat"] as ShaderMaterial).set_shader_parameter("mirror_vp", vpm)
		# The picture: FM3 draws its mirrors as a separate scene from a rear camera, level, a fixed field of view: the
		# middle mirror straight back, the side mirrors along their reflection without its pitch. (Optically reflected,
		# the CR-X's middle mirror, its glass tilted 11 deg down and the eye 4 cm below it, looked 14-22 deg down at the
		# asphalt, magnified, where the game's shows the stands and the track behind.)
		var ne := n if (e - c).dot(n) > 0.0 else -n
		var dir := ne if String((mr["mesh"] as Node).name).contains("mirrorMiddle") else ((c - e) - n * (2.0 * (c - e).dot(n)))
		var level := dir - car_up * dir.dot(car_up)
		if level.length() > 0.01:
			var ln := level.normalized()
			cam3.global_transform = Transform3D(Basis(), e2).looking_at(e2 + ln * cos(deg_to_rad(MIRROR_PITCH)) + car_up * sin(deg_to_rad(MIRROR_PITCH)), car_up)
		cam3.fov = MIRROR_FOV
		cam3.near = 0.3
		(mr["mat"] as ShaderMaterial).set_shader_parameter("active", true)


func _update_mirrors_game(player, in_car: bool, eye: Transform3D) -> void:
	var any := false
	for mr in _mirrors:
		var on: bool = _mirrors_on and in_car and mr["car"] == player and (mr["mesh"] as Node3D).visible
		var mat := mr["mat"] as ShaderMaterial
		if not on:
			if mr.get("active_set", true):  # (2026-12-07: once, not every frame: a set queues a uniform upload)
				mat.set_shader_parameter("active", false)
				mr["active_set"] = false
			continue
		any = true
		if mr.get("active_set", false) and _mirror_game_vp != null:
			continue  # (its parameters below are set already and do not change)
		mr["active_set"] = true
		if _mirror_game_vp == null:
			var vp := SubViewport.new()
			vp.size = MIRROR_GAME_SIZE
			vp.positional_shadow_atlas_size = 0
			# (2026-12-14: 4x, the chain-link fences came out as dots without)  FM3_MIRROR_MSAA=0|2|4
			vp.msaa_3d = {"0": Viewport.MSAA_DISABLED, "2": Viewport.MSAA_2X}.get(_ev("FM3_MIRROR_MSAA"), Viewport.MSAA_4X)
			vp.mesh_lod_threshold = 4.0
			var c3 := Camera3D.new()
			c3.cull_mask = 0xFFFFF & ~COCKPIT_LAYER & ~MERGE_CUBE_LAYER & ~HUD_MIRROR_LAYER  # (not the cube's merged meshes, TRACK-MERGE.md)
			c3.add_to_group("fm3_side_view")  # (the shadowless sun, _sun_layers)
			if _sun_layers_on:
				c3.cull_mask = (c3.cull_mask & ~SUN_MAIN_LAYER) | SUN_AUX_LAYER
			c3.far = _mirror_far()
			c3.near = 0.3
			c3.keep_aspect = Camera3D.KEEP_HEIGHT
			c3.fov = float(_ev("FM3_MIRROR_FOV")) if _ev("FM3_MIRROR_FOV") != "" else MIRROR_GAME_FOV
			vp.add_child(c3)
			root.add_child(vp)
			_mirror_game_vp = vp
			_mirror_game_cam = c3
			_mirror_mask_apply()
		var nm := String((mr["mesh"] as Node).name)
		var ur := Vector2(0.0, 1.0)
		for k in MIRROR_U:
			if nm.contains(k):
				ur = MIRROR_U[k]
		mat.set_shader_parameter("view_tex", _mirror_game_vp.get_texture())
		mat.set_shader_parameter("game_uv", true)
		mat.set_shader_parameter("u_range", ur)
		mat.set_shader_parameter("flip_v", _ev("FM3_MIRROR_FLIPV") != "0")
		mat.set_shader_parameter("flip_u", _ev("FM3_MIRROR_FLIPU") != "0")
		var tk := float(_ev("FM3_MIRROR_TINT")) if _ev("FM3_MIRROR_TINT") != "" else MIRROR_GAME_TINT
		mat.set_shader_parameter("tint", Vector3(tk, tk, tk))
		mat.set_shader_parameter("active", true)
		if nm.contains("mirrorMiddle"):
			# the rear camera's place from the middle mirror's glass (2026-11-30, two cars decoded: the CR-X at eye +
			# (-0.353, 0.184, 0.556), its glass at (-0.36, 0.06, -0.44); the RSX at (0.358, 0.044, 0.538), its glass
			# at (0.35, 0.08, -0.45), its driver on the other side): beside the eye as the glass (the car's centre line),
			# MIRROR_CAM_UP above the eye, MIRROR_GAME_OFFSET.z behind it
			var gc_l: Vector3 = eye.affine_inverse() * ((mr["mesh"] as Node3D).global_transform * (mr["centre"] as Vector3))
			_mirror_cam_off = Vector3(gc_l.x, MIRROR_CAM_UP, MIRROR_GAME_OFFSET.z)
			if not _mirror_game_logged:
				print("world_view: mirrors (game): the middle mirror's glass at eye-local %s: rear camera at eye + %s" % [gc_l, _mirror_cam_off])
				_mirror_game_logged = true
	if _mirror_game_vp == null:
		return
	# (2026-12-08: FM3_MIRROR_HZ=<n>: the mirror's view rendered at most n times a second (the game redraws its mirror at its
	# own 60 Hz); 0 / unset: every frame. FM3_MIRRORHZ_TOGGLE flips every frame / 60 for a same-boot A/B)
	var mhz_ := _mirror_hz_override if _mirror_hz_override >= 0 else int(_opt("mirror_hz", "FM3_MIRROR_HZ"))
	if any and mhz_ > 0:
		var now_ms_ := Time.get_ticks_usec()
		if now_ms_ - _mirror_last_us >= 1000000 / mhz_:
			_mirror_last_us = now_ms_
			_mirror_game_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		elif _mirror_game_vp.render_target_update_mode == SubViewport.UPDATE_ALWAYS:
			_mirror_game_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	else:
		_mirror_game_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if any else SubViewport.UPDATE_DISABLED
	if any:
		var off := _mirror_cam_off if _mirror_cam_off != Vector3.INF else MIRROR_GAME_OFFSET
		if _ev("FM3_MIRROR_OFFSET") != "":
			var o_ := _ev("FM3_MIRROR_OFFSET").split_floats(",")
			off = Vector3(o_[0], o_[1], o_[2])
		var b := eye.basis.orthonormalized()
		# (looking back along the view's own axis, pitch mirrored; the same up: a turn of 180 deg about the view's up)
		var mb := Basis(-b.x, b.y, -b.z)
		if _ev("FM3_MIRROR_PITCH") != "":  # (tests: degrees up)
			mb = mb.rotated(mb.x, deg_to_rad(float(_ev("FM3_MIRROR_PITCH"))))
		_mirror_game_cam.global_transform = Transform3D(mb, eye.origin + b * off)


# Liveries from the running game (tools/live_liveries.py -> out/cars/live_liveries/<car>.png + index.json): checked
# about once a second; each car's body paint takes its livery (fm3_carpaint.gdshader livery) once it has a library
# model. The player's custom paint lives only there (the car object holds the database colour, PLAN-CARS).
var _livery_mtime := 0
var _livery_next_ms := 0
var _livery_applied := {}
var _livery_names := {}
var _library_cars := {}  # cars dressed from the car library (the captured ones carry their paint in their texture)


func _poll_liveries() -> void:
	if Time.get_ticks_msec() < _livery_next_ms or _gltf_path == "":
		return
	_livery_next_ms = Time.get_ticks_msec() + 1000
	var dir := _gltf_path.get_base_dir().path_join("../cars/live_liveries").simplify_path()
	var idx := dir.path_join("index.json")
	if not FileAccess.file_exists(idx):
		return
	var mt := FileAccess.get_modified_time(idx)
	if mt != _livery_mtime:
		_livery_mtime = mt
		_livery_applied.clear()
	var data = JSON.parse_string(FileAccess.get_file_as_string(idx))
	if not (data is Dictionary):
		return
	_livery_names = data
	for car in _car_names:
		# (keyed <car>_c<colour> since 2026-11-30, tools/live_liveries.py: the same car in another colour, another
		# race's, is another livery; the older name-only key as a fallback)
		var nm := String(_car_names[car]["name"]).to_lower() + "_c" + str(int(_car_names[car]["color"]))
		if not data.has(nm):
			nm = String(_car_names[car]["name"]).to_lower()
		if _livery_applied.has(car) or not data.has(nm) or not _library_cars.has(car):
			continue
		if data[nm] is Dictionary and bool(data[nm].get("player", false)) and int(car) != int(_merge_player):
			continue  # (the player's own paint: not on an AI car of the same model and colour; Fujimi's red CR-X, 2026-12-12)
		var img := Image.load_from_file(dir.path_join(nm + ".png"))
		if img == null:
			continue
		img.generate_mipmaps()
		var tex := ImageTexture.create_from_image(img)
		var n := 0
		for p in _car_parts:
			if p[1] != car or not String((p[0] as Node).name).begins_with("carbin_"):
				continue
			var mi := p[0] as MeshInstance3D
			for s in mi.get_surface_override_material_count():
				var sm := mi.get_surface_override_material(s) as ShaderMaterial
				if sm != null and sm.shader == CARPAINT_SHADER and not sm.has_meta("booth"):  # (the paint booth's parts keep their colour)
					sm.set_shader_parameter("albedo_tex", tex)
					sm.set_shader_parameter("livery", true)
					n += 1
		_livery_applied[car] = true
		print("world_view: live car %08X (%s): livery from the game on %d paint surfaces" % [car, nm, n])


var _track_light_cache := {}
var _blend_mats := []  # the track's blend materials (their road specular needs the sun direction, set once it is known)
# The road's sun specular (the game's formula, fm3_blend.gdshaderinc), on since the game's exposure is in (2026-11-25):
# MapleValley facing the sun 36.1 -> 25.8 live (before the exposure it overshot: glare 253 vs 176); Motegi 23.4,
# Catalunya 20.3 (no harm). FM3_NO_ROAD_SPEC=1: off.
var _no_road_spec := _ev("FM3_NO_ROAD_SPEC") != ""
# FM3_HDR=1 (opt-in, 2026-12-01): the window and the measuring view in floating point, the blend shaders' colour kept
# above 1 (out_max), the exposure pass reading the linear HDR picture (fm3_exposure.gdshader hdr_in): the game's scene is
# HDR before its final pass (the road glare 1-2.7x white on MapleValley), ours was clipped at 1 first
var _hdr := _ev("FM3_HDR") == "1"
const HDR_MAX := 64.0
# The generic road recipe's grain mip bias (Fujimi's asphalt; see _blend_material): 0 with anisotropy off; +1 with
# 16x (2026-12-01: 16x made it speckled again, live near-right road detail 19.1 against the game's 9.6; offline from the
# live camera 0 / 1 / 2: 29.7 / 16.5 / 8.3 there, left road 20.6 / 15.1 / 11.5 vs 14.2). The ovly recipe (AmalfiGP's
# cobbles) keeps 0
const GRAIN_BIAS_GENERIC := 0.0
const GRAIN_BIAS_DECODED := 0.0  # (2026-12-02: the decoded recipes; see _blend_material)
# (AmalfiGP's cobbles, the ovly recipe: +1.5 tried 2026-12-01 from an offline region that held the game's car (no cars
# offline): live the near cobbles went blurry (tile detail 28 vs ours 13); the game's own fetches are at -1.19 / -1.375.
# Live A/B (agp_ovly_ab.ps1, one boot each) 0 / -1: mean |diff| 21.5 / 19.4, sharpness over the tiles 0.87 / 0.96 of the
# game's, no tile too sharp at -1)
const GRAIN_BIAS_OVLY := 0.0
const BLEND3_TEX_BIAS := -1.0
# The game's texture LOD biases (fm3_baked / fm3_blend tex_bias, lm_bias; 2026-12-01, read from a MapleValley capture's
# fetch constants: track diffuse -1.1875, lightmaps -0.75). FM3_TEX_BIAS / FM3_LM_BIAS=<b> override (0 = Godot's)
# (2026-12-14: -0.75, what the game's own fetches carry, now that the mips are the game's too (.bct); until then 0 and a bias of the base
# layers alone: fine detail's correlation with the game CrownJewel 0.926 -> 0.934, Mugello 0.896 -> 0.898, its strength 1.02 / 0.99)
var _tex_bias := float(_ev("FM3_TEX_BIAS")) if _ev("FM3_TEX_BIAS") != "" else -0.75
var _lm_bias := float(_ev("FM3_LM_BIAS")) if _ev("FM3_LM_BIAS") != "" else -0.75  # (2026-12-14: the game's, every lightmap fetch)


# The static world's ambient / sun (c247 / c248) from the track's TrackSettings DarkColor / LightColor, written by
# fm3_track_export.py beside the glTF (<name>_track.json); without it the shaders keep CrownJewel's.
const BAKED_ARRAY1_SHADER = preload("res://viewer/fm3_baked_array1.gdshader")
const BAKED_ARRAY1_CUT_SHADER = preload("res://viewer/fm3_baked_array1_cut.gdshader")
const MERGE_CELL := 256.0
var _merge_nodes := []  # the merged MeshInstance3Ds (TRACK-MERGE.md)
var _merge_sources := []  # the meshes they replace (hidden)
var _merge_done := false
var _vs_mode := 0  # (FM3_VSYNC_TOGGLE)
var _hyb_mode := 1  # (FM3_HYB_TOGGLE)
var _merge_mode := 1  # (FM3_MERGE_TOGGLE: 1 the merged meshes drawn, 0 their sources)
const MERGE_CLASSES := 16


# TRACK-MERGE.md step 1 (2026-12-05; FM3_MERGE_BAKED=1, with our Godot build's FM3Live): the visible fm3_baked meshes
# (opaque and cut-out, lightmapped) merged per 256 m cell and render layer, their albedo textures and lightmaps in
# texture arrays per size class (fm3_baked_arrays.gdshader); the originals hidden. For the layout shown now (a layout
# change does not redo it yet).
# Occlusion culling (2026-12-05, FM3_OCCLUDERS=1; Godot's raycast occlusion, in our build): the track's large opaque
# meshes (fm3_baked opaque / fm3_blend, at least FM3_OCC_MIN m across, default 30) as occluders, one ArrayOccluder3D per
# 256 m cell; the views (window, triple screens, the live cube's faces) cull what they hide. Cut-outs and blended
# surfaces never occlude (fences, trees, glass).
var _occluders_made := 0
var _occ_mode := 2  # (FM3_OCC_TOGGLE: the occlusion mode now; starts as _build_occluders leaves it)


func _build_occluders() -> void:
	if _scene == null:
		return
	var t0 := Time.get_ticks_msec()
	var min_size := float(_ev("FM3_OCC_MIN")) if _ev("FM3_OCC_MIN") != "" else 30.0
	var cells := {}  # cell -> [PackedVector3Array, PackedInt32Array]
	var used := 0
	var tris := 0
	for n in _scene.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh == null or not mi.is_visible_in_tree() or mi.mesh.get_surface_count() != 1:
			continue
		var sm = mi.get_surface_override_material(0)
		if not (sm is ShaderMaterial) or not (_shader_base((sm as ShaderMaterial).shader) == BAKED_SHADER or _shader_base((sm as ShaderMaterial).shader) == BLEND_SHADER):
			continue
		if sm.get_shader_parameter("alpha_cut") != null and float(sm.get_shader_parameter("alpha_cut")) >= 0.0:
			continue  # (a cut-out with the opaque shader)
		var bb := mi.global_transform * mi.mesh.get_aabb()
		if bb.size.length() < min_size:
			continue
		var arr := _surface_arrays(mi.mesh, 0)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var ix = arr[Mesh.ARRAY_INDEX]
		if v.is_empty():
			continue
		var ctr := bb.get_center()
		var key := Vector2i(int(floor(ctr.x / 256.0)), int(floor(ctr.z / 256.0)))
		if not cells.has(key):
			cells[key] = [PackedVector3Array(), PackedInt32Array()]
		var cv: PackedVector3Array = cells[key][0]
		var ci: PackedInt32Array = cells[key][1]
		var base := cv.size()
		var xf := mi.global_transform
		for p_ in v:
			cv.append(xf * p_)
		if ix is PackedInt32Array and not (ix as PackedInt32Array).is_empty():
			for i_ in ix:
				ci.append(base + i_)
			tris += (ix as PackedInt32Array).size() / 3
		else:
			for i_ in v.size():
				ci.append(base + i_)
			tris += v.size() / 3
		cells[key] = [cv, ci]
		used += 1
	for key in cells:
		var oc := ArrayOccluder3D.new()
		oc.set_arrays(cells[key][0], cells[key][1])
		var oi := OccluderInstance3D.new()
		oi.occluder = oc
		_scene.add_child(oi)
		_occluders_made += 1
	root.use_occlusion_culling = true
	for scr in _screens:
		(scr["viewport"] as Viewport).use_occlusion_culling = true
	# (FM3_OCC_CUBE=0: not in the cube's faces; live, occlusion raised the cube's CPU 1.04 -> 1.81 ms a frame)
	for vp_ in (_live_cube_vps if _ev("FM3_OCC_CUBE") != "0" else []):
		(vp_ as Viewport).use_occlusion_culling = true
	print("world_view: occluders: %d meshes (>= %.0f m), %d triangles in %d cells, %d ms" % [used, min_size, tris, _occluders_made, Time.get_ticks_msec() - t0])


# Every camera but the live cube's leaves the merged meshes' layer out (the hybrid's merged meshes are the cube's alone;
# the full merge's carry their sources' layers). Called after a merge and when cameras are made.
func _merge_cam_masks() -> void:
	for c in root.find_children("*", "Camera3D", true, false):
		var cam_ := c as Camera3D
		if _live_cube_cams.has(cam_):
			cam_.cull_mask |= MERGE_CUBE_LAYER
		elif cam_ == _mirror_game_cam:
			_mirror_mask_apply()
		else:
			cam_.cull_mask &= ~MERGE_CUBE_LAYER


# (2026-12-08) The in-car mirror's view through the hybrid's merged track meshes, as the cube sees them (FM3_MIRROR_MERGED=1;
# FM3_MIRRORMERGE_TOGGLE=1 flips it for a same-boot A/B, paired paused pictures): the mirror's scene render drew the
# merged meshes' ~700 sources one by one.
var _mirror_merged := _ev("FM3_MIRROR_MERGED") == "1"


func _mirror_mask_apply() -> void:
	if _mirror_game_cam == null:
		return
	var m := _mirror_game_cam.cull_mask
	if _mirror_merged:
		m = (m & ~CUBE_SKIP_LAYER) | MERGE_CUBE_LAYER
	else:
		m = (m | CUBE_SKIP_LAYER) & ~MERGE_CUBE_LAYER
	_mirror_game_cam.cull_mask = m


# The merge's mode: FM3_MERGE_BAKED=0 off, 1 everywhere, 2 the hybrid (the reflection cube only). Default since
# 2026-12-06 the hybrid with our Godot build (FM3Live; the official exe has no merge): within one boot the cube drew 31 %
# fewer draws (1,173 -> 805 a frame) and the race ran 154 -> 159 fps, the screens' picture identical offline.
static func _merge_setting() -> String:
	var v := _ev("FM3_MERGE_BAKED")
	if v != "":
		return v
	return "2" if ClassDB.class_exists("FM3Live") else "0"


var _merge_pvs := {}  # PVS cell -> the merged meshes hidden in it (all their sources are)
var _merge_pvs_on := true  # (FM3_MERGEPVS_TOGGLE)


func _merge_baked() -> void:
	var nat_ = _fm3_live()
	if nat_ == null or _scene == null:
		print("world_view: merge: needs our Godot build (FM3Live)")
		return
	var t0 := Time.get_ticks_msec()
	_merge_gen += 1
	if not _merge_async.is_empty():
		WorkerThreadPool.wait_for_group_task_completion(int(_merge_async["task"]))  # (an earlier one still merging: dropped)
	_merge_async = {}
	# (again after a layout change: the previous merge undone first, its sources shown again; the layout's own
	# visibility, set just before, decides what is merged now)
	for m_ in _merge_nodes:
		if is_instance_valid(m_):
			(m_ as Node).queue_free()
	_merge_nodes.clear()
	var layout_ctl_ := {}  # (the layout meshes: _layout_apply has just set their visibility for the new layout)
	for e_ in _layout_nodes:
		layout_ctl_[(e_[0] as Object).get_instance_id()] = true
	for src_ in _merge_sources:
		if not is_instance_valid(src_):
			continue
		if (src_ as Node).has_meta("fm3_merge_layers"):
			(src_ as VisualInstance3D).layers = int((src_ as Node).get_meta("fm3_merge_layers"))
			(src_ as Node).remove_meta("fm3_merge_layers")
		elif not layout_ctl_.has((src_ as Object).get_instance_id()):
			(src_ as MeshInstance3D).visible = true
	_merge_sources.clear()
	_merge_done = true
	# (FM3_MERGE_BAKED=2, the hybrid: the merged meshes only in the live reflection cube (128-px faces: their GPU cost
	# there is nothing, the draws they save are many), the originals in every other view; =1: everywhere)
	var hybrid_ := _merge_setting() == "2"
	var cands := []
	for n in _scene.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if not mi.is_visible_in_tree() or mi.mesh == null or mi.mesh.get_surface_count() != 1:
			continue
		var sm = mi.get_surface_override_material(0)
		if not (sm is ShaderMaterial):
			continue
		var sh = _shader_base((sm as ShaderMaterial).shader)
		if sh != BAKED_SHADER and sh != BAKED_CUT_SHADER:
			continue
		if bool(sm.get_shader_parameter("use_vlight")):
			continue
		if hybrid_ and (mi.layers & CUBE_SKIP_LAYER) != 0:
			continue  # (the cube leaves it out anyway)
		if _sw != null and mi.has_meta("fm3_sw"):
			continue  # (the static world draws it in every view, the cube's faces too)
		if mi.has_meta("fm3_lod_off"):
			continue  # (drawn by distance: a merge would draw every level at once)
		var at = sm.get_shader_parameter("albedo_tex")
		var lt = sm.get_shader_parameter("light_tex")
		if not (at is Texture2D) or not (lt is Texture2D):
			continue
		cands.append([mi, sm, sh == BAKED_CUT_SHADER, at, lt, (sm as ShaderMaterial).get_meta("fm3_var", [false, false])])
	var tph_ := [Time.get_ticks_msec()]  # (phase times: candidates, images, arrays, groups, meshes)
	# the texture classes: (size, format, mips) -> its images and each texture's layer
	var classes := [{}, {}]  # albedo, lightmap: key -> {"imgs": [], "layer": {texture id: layer}, "n": meshes}
	var tex_cls := {}  # texture id -> [class key]
	for c in cands:
		for j in 2:
			var tx := c[3 + j] as Texture2D
			var id_ := tx.get_instance_id()
			var cl_: Dictionary = classes[j]
			if not tex_cls.has(id_):
				var im := tx.get_image() if not (tx is Texture2DRD) else null
				if im == null:
					continue
				var key := "%dx%d f%d m%d" % [im.get_width(), im.get_height(), im.get_format(), int(im.has_mipmaps())]
				tex_cls[id_] = key
				if not cl_.has(key):
					cl_[key] = {"imgs": [], "layer": {}, "n": 0}
				if not (cl_[key]["layer"] as Dictionary).has(id_):
					(cl_[key]["layer"] as Dictionary)[id_] = (cl_[key]["imgs"] as Array).size()
					(cl_[key]["imgs"] as Array).append(im)
			if tex_cls.has(id_) and cl_.has(tex_cls[id_]):
				cl_[tex_cls[id_]]["n"] = int(cl_[tex_cls[id_]]["n"]) + 1
	tph_.append(Time.get_ticks_msec())
	# at most MERGE_CLASSES classes each (the most used); meshes in the others stay as they are
	var arrays := [[], []]
	var cls_index := [{}, {}]
	for j in 2:
		var keys := (classes[j] as Dictionary).keys()
		keys.sort_custom(func(a, b): return int(classes[j][a]["n"]) > int(classes[j][b]["n"]))
		for k in mini(keys.size(), MERGE_CLASSES):
			var ta := Texture2DArray.new()
			if ta.create_from_images(classes[j][keys[k]]["imgs"]) != OK:
				print("world_view: merge: texture array %s failed" % keys[k])
				continue
			cls_index[j][keys[k]] = (arrays[j] as Array).size()
			(arrays[j] as Array).append(ta)
	tph_.append(Time.get_ticks_msec())
	# (2026-12-08, TRACK-MERGE.md step 2 phase 2) The PVS kept for merged meshes: each source's "hidden in" cells for
	# this layout join the group key, and a merged mesh is hidden in those cells (_pvs_tick, _merge_pvs). FM3_MERGE_PVS=0:
	# merged without it (a merged mesh then always drawn, as before).
	_merge_pvs = {}
	var pvs_sig_ := {}  # source instance id -> its cells (a string key)
	var pvs_lay_ := str(_layout if _layout >= 0 else _layout_default)
	if _ev("FM3_MERGE_PVS") != "0" and not _pvs.is_empty() and (_pvs["layouts"] as Dictionary).has(pvs_lay_):
		var hide_: Array = _pvs["layouts"][pvs_lay_]["hide"]
		var cells_of_ := {}
		for ci_ in hide_.size():
			for k_ in hide_[ci_]:
				var mi_ = _pvs_nodes[int(k_)] if int(k_) < _pvs_nodes.size() else null
				if mi_ != null and is_instance_valid(mi_):
					var id_ := (mi_ as Object).get_instance_id()
					if not cells_of_.has(id_):
						cells_of_[id_] = []
					(cells_of_[id_] as Array).append(ci_)
		for id_ in cells_of_:
			pvs_sig_[id_] = ",".join((cells_of_[id_] as Array).map(func(x): return str(x)))
	# groups: (cut, render layers, cell, PVS cells)
	var groups := {}
	for c in cands:
		var mi := c[0] as MeshInstance3D
		var ka = tex_cls.get((c[3] as Texture2D).get_instance_id())
		var kl = tex_cls.get((c[4] as Texture2D).get_instance_id())
		if ka == null or kl == null or not cls_index[0].has(ka) or not cls_index[1].has(kl):
			continue
		var bb := mi.global_transform * mi.mesh.get_aabb()
		var ctr := bb.get_center()
		var sm := c[1] as ShaderMaterial
		var col = sm.get_shader_parameter("albedo_color")
		var cc := col as Color if col is Color else Color(1, 1, 1, 1)
		var flags := (1 if bool(sm.get_shader_parameter("clamp_v")) else 0) + (2 if bool(sm.get_shader_parameter("tree_fade")) else 0)
		var acut = sm.get_shader_parameter("alpha_cut")
		var cell_ := float(_ev("FM3_MERGE_CELL")) if _ev("FM3_MERGE_CELL") != "" else MERGE_CELL  # (tests: the cell size, m)
		# (one albedo and one lightmap class per merged mesh, sampled as fm3_baked does)
		var gk := [bool(c[2]), mi.layers, int(floor(ctr.x / cell_)), int(floor(ctr.z / cell_)), ka, kl,
			float(acut) if acut != null else -1.0, flags,  # (+ the material's cut-out and flags: uniforms of the merged one)
			String(pvs_sig_.get(mi.get_instance_id(), "")),
			bool(c[5][0]), bool(c[5][1])]  # (one-sided / no car shadow in the game: the merged mesh's shader variant)
		if not groups.has(gk):
			groups[gk] = [[], [], PackedFloat32Array(), [], c[1]]  # (+ a source material: the group's shared parameters)
		var g: Array = groups[gk]
		(g[0] as Array).append(mi.mesh)
		(g[1] as Array).append(mi.global_transform)
		var pf_: PackedFloat32Array = g[2]  # (packed arrays are values: appended here, stored back below)
		pf_.append_array(PackedFloat32Array([
			classes[0][ka]["layer"][(c[3] as Texture2D).get_instance_id()], classes[1][kl]["layer"][(c[4] as Texture2D).get_instance_id()],
			float(acut) if acut != null else -1.0, flags,
			cc.r, cc.g, cc.b, cc.a]))
		g[2] = pf_
		(g[3] as Array).append(mi)
	# (2026-12-09) The C++ merges on a worker (hybrid only: the cube draws the sources until the merged meshes exist;
	# FM3_MERGE_ASYNC=0: here, as before): on the Nordschleife they held the main thread ~1.8 s at the start.
	var keys_ := groups.keys()
	var st_ := {"gen": _merge_gen, "groups": groups, "keys": keys_, "results": [], "arrays": arrays, "cls_index": cls_index,
		"classes": classes, "hybrid": hybrid_, "t0": t0, "tph": tph_, "cands": cands.size(), "nat": nat_}
	(st_["results"] as Array).resize(keys_.size())
	if hybrid_ and _ev("FM3_MERGE_ASYNC") != "0":
		st_["task"] = WorkerThreadPool.add_group_task(_merge_job.bind(st_), keys_.size(), -1, false, "track merge")
		_merge_async = st_
		print("world_view: merge (hybrid): %d groups merging on a worker (%d ms so far)" % [keys_.size(), Time.get_ticks_msec() - t0])
		return
	for i_ in keys_.size():
		_merge_job(i_, st_)
	_merge_apply(st_)


var _merge_gen := 0  # (a newer merge's results replace an older one's)
var _merge_async := {}  # (the merge running on a worker, polled in _merge_async_poll)


static func _merge_job(i: int, st: Dictionary) -> void:
	var g: Array = st["groups"][st["keys"][i]]
	st["results"][i] = (st["nat"] as Object).call("merge", g[0], g[1], g[2])


func _merge_async_poll() -> void:
	if _merge_async.is_empty() or not WorkerThreadPool.is_group_task_completed(int(_merge_async["task"])):
		return
	var st_ := _merge_async
	_merge_async = {}
	WorkerThreadPool.wait_for_group_task_completion(int(st_["task"]))
	if int(st_["gen"]) != _merge_gen or _scene == null:
		return  # (a layout change started another merge meanwhile)
	_merge_apply(st_)


# The merged meshes, one material each (the shared parameters from one of its sources).
func _merge_apply(st_: Dictionary) -> void:
	var ta0_ := Time.get_ticks_msec()
	var groups: Dictionary = st_["groups"]
	var arrays: Array = st_["arrays"]
	var cls_index: Array = st_["cls_index"]
	var classes: Array = st_["classes"]
	var hybrid_ := bool(st_["hybrid"])
	var t0 := int(st_["t0"])
	var tph_: Array = st_["tph"]
	var made := 0
	var merged_src := 0
	for i_ in (st_["keys"] as Array).size():
		var gk = st_["keys"][i_]
		var g: Array = groups[gk]
		var mesh_ = st_["results"][i_]
		if mesh_ == null or (mesh_ as ArrayMesh).get_surface_count() == 0:
			continue
		var sm2 := ShaderMaterial.new()
		sm2.shader = BAKED_ARRAY1_CUT_SHADER if bool(gk[0]) else BAKED_ARRAY1_SHADER
		if bool(gk[9]) or bool(gk[10]):
			_track_variant_apply(sm2, bool(gk[9]), bool(gk[10]))
		for p_ in ["tex_bias", "lm_bias", "ambient", "sun", "gain", "shadow_strength", "shadow_tint", "alpha_mip_k", "tree_fade_max", "tree_cut"]:
			var v_ = (g[4] as ShaderMaterial).get_shader_parameter(p_)  # (the cut-outs' own tex_bias, _cutout_tests)
			if v_ != null:
				sm2.set_shader_parameter(p_, v_)
		sm2.set_shader_parameter("alpha_cut", float(gk[6]))
		sm2.set_shader_parameter("clamp_v", (int(gk[7]) & 1) != 0)
		sm2.set_shader_parameter("tree_fade", (int(gk[7]) & 2) != 0)
		sm2.set_shader_parameter("albedo_arr", arrays[0][cls_index[0][gk[4]]])
		sm2.set_shader_parameter("light_arr", arrays[1][cls_index[1][gk[5]]])
		var mi2 := MeshInstance3D.new()
		mi2.name = "merged_baked_%d" % made
		mi2.mesh = mesh_
		mi2.material_override = sm2
		if _ev("FM3_MERGE_ORIGMAT") == "1" and (g[3] as Array).size() == 1:
			mi2.material_override = g[4]  # (test: a one-mesh group drawn with its own fm3_baked material: the vertex format alone)
		mi2.layers = MERGE_CUBE_LAYER if hybrid_ else int(gk[1])
		mi2.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_scene.add_child(mi2)
		_merge_nodes.append(mi2)
		if String(gk[8]) != "":
			for cs_ in String(gk[8]).split(","):
				if not _merge_pvs.has(int(cs_)):
					_merge_pvs[int(cs_)] = []
				(_merge_pvs[int(cs_)] as Array).append(mi2)
		made += 1
		merged_src += (g[0] as Array).size()
		for src_ in g[3]:
			if hybrid_:
				(src_ as Node).set_meta("fm3_merge_layers", (src_ as VisualInstance3D).layers)
				# (out of the cube, which draws the merged one: the cube's mask must match none of its layers, so layer 1 is
				# taken off, not only CUBE_SKIP_LAYER added (2026-12-06: with |= the cube drew the 724 sources AND their
				# merged meshes); every other camera and the suns' light masks include CUBE_SKIP_LAYER)
				(src_ as VisualInstance3D).layers = ((src_ as VisualInstance3D).layers & ~1) | CUBE_SKIP_LAYER
			else:
				(src_ as MeshInstance3D).visible = false  # (only once its group's mesh exists)
			_merge_sources.append(src_)
	if _ev("FM3_MERGE_LOG") == "1":
		for j_ in 2:
			for k_ in (classes[j_] as Dictionary):
				print("world_view: merge: %s class %s: %d textures, %d meshes" % [["albedo", "lightmap"][j_], k_, (classes[j_][k_]["imgs"] as Array).size(), int(classes[j_][k_]["n"])])
	_merge_cam_masks()
	_pvs_cell = -3  # (the PVS applied again: the merged meshes are new)
	var lay_set_ := {}
	for src_ in _merge_sources:
		if is_instance_valid(src_):
			lay_set_["0x%X" % (src_ as VisualInstance3D).layers] = int(lay_set_.get("0x%X" % (src_ as VisualInstance3D).layers, 0)) + 1
	var cube_mask_ := (_live_cube_cams[0] as Camera3D).cull_mask if not _live_cube_cams.is_empty() else -1
	print("world_view: merge sources' layers %s; cube cull mask 0x%X" % [str(lay_set_), cube_mask_])
	print("world_view: merge%s: %d baked meshes -> %d merged (%d candidates; albedo classes %d of %d, lightmap classes %d of %d) in %d ms (candidates %d, texture read-backs %d, arrays %d, groups and merges %d, nodes %d on the main thread)" % [
		" (hybrid: the cube only)" if hybrid_ else "", merged_src, made, int(st_["cands"]), (arrays[0] as Array).size(), (classes[0] as Dictionary).size(), (arrays[1] as Array).size(), (classes[1] as Dictionary).size(), Time.get_ticks_msec() - t0,
		int(tph_[0]) - t0, int(tph_[1]) - int(tph_[0]), int(tph_[2]) - int(tph_[1]), ta0_ - int(tph_[2]), Time.get_ticks_msec() - ta0_])


# A track material's sun highlight (tools/fm3_spec.py, drawn by the static world: draw_frag.glsl sun_highlight): in fields its
# recipe does not use. FM3_HIGHLIGHT=0: none.
func _highlight(sm: ShaderMaterial, sp) -> void:
	if sp is Array and (sp as Array).size() >= 5 and _ev("FM3_HIGHLIGHT") != "0":
		sm.set_shader_parameter("add0", Vector3(sp[0], sp[1], sp[2]))
		sm.set_shader_parameter("tint2", Vector3(sp[3], sp[4], 2.0))


# ... and the highlights of more than the base texture (extras fm3_hl, fm3_spec.highlight2): 'mix', the layers' alphas mixed as
# their colours; 'tex', a specular texture of its own (tex3). FM3_HIGHLIGHT=1: only the first kind above.
func _highlight2(sm: ShaderMaterial, m: BaseMaterial3D, gltf_path: String) -> void:
	var hl = m.get_meta("extras").get("fm3_hl") if m.has_meta("extras") and m.get_meta("extras") is Dictionary else null
	if not (hl is Dictionary) or _ev("FM3_HIGHLIGHT") in ["0", "1"]:
		return
	var kind_ := {"line": 5.0, "skid": 6.0, "edgelow": 7.0, "edgehigh": 8.0, "noskid": 9.0}.get(String(hl["kind"]), 0.0) as float
	if kind_ > 0.0:
		# (with the track's road settings: the lines, the skidded shoulders, the road's edges: fm3_spec.highlight_road)
		sm.set_shader_parameter("tint2", Vector3(hl["k"], hl["p"], kind_))
		if kind_ < 7.0:
			sm.set_shader_parameter("add0", Vector3(hl["p1"], hl["src"], hl["ch"]))
		if hl.has("tex"):
			sm.set_shader_parameter("tex3", _load_tex(gltf_path, String(hl["tex"])))
			sm.set_shader_parameter("scale3", Vector2(hl["scale"][0], hl["scale"][1]))
		return
	var tex_ := String(hl["kind"]) == "tex"
	sm.set_shader_parameter("tint2", Vector3(hl["k"], hl["p"], 4.0 if tex_ else 3.0))
	if tex_:
		sm.set_shader_parameter("add0", Vector3(hl["p1"], hl.get("k0", 0.0), 0.0))
		sm.set_shader_parameter("tex3", _load_tex(gltf_path, String(hl["tex"])))
		sm.set_shader_parameter("scale3", Vector2(hl["scale"][0], hl["scale"][1]))


func _apply_track_light(sm: ShaderMaterial, gltf_path: String) -> void:
	if not _track_light_cache.has(gltf_path):
		var f := gltf_path.get_basename() + "_track.json"
		_track_light_cache[gltf_path] = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else {}
	var t = _track_light_cache[gltf_path]
	# (tests: FM3_SHADOW_K=<s>: how dark the cars' and people's sun shadows on the track are, 0..1)
	if _ev("FM3_SHADOW_K") != "":
		sm.set_shader_parameter("shadow_strength", float(_ev("FM3_SHADOW_K")))
	if _hdr or _post_on():
		sm.set_shader_parameter("out_max", HDR_MAX)
	if _tex_bias != 0.0:
		sm.set_shader_parameter("tex_bias", _tex_bias)
	if _lm_bias != 0.0:
		sm.set_shader_parameter("lm_bias", _lm_bias)
	if not (t is Dictionary):
		return
	if t.has("ShadowColor") and _ev("FM3_SHADOW_K") == "" and _ev("FM3_NO_SHADOW_COLOR") == "":
		# a car's / person's sun shadow on the track: the track's ShadowColor (TrackSettings.xml, gamma) in linear light,
		# per channel (CrownJewel 0.32 / 0.37 / 0.45 -> ~0.11, what the fitted shadow_strength 0.85 gave; RoadAtlanta
		# 0.49 / 0.50 / 0.53 lighter, Sebring darker). FM3_NO_SHADOW_COLOR=1: the single strength as before.
		var sc: Array = t["ShadowColor"]
		_track_shadow_color = Color(sc[0], sc[1], sc[2])
		sm.set_shader_parameter("shadow_tint", Vector3(pow(sc[0], 2.2), pow(sc[1], 2.2), pow(sc[2], 2.2)))
	if t.has("DarkColor"):
		sm.set_shader_parameter("ambient", Vector3(t["DarkColor"][0], t["DarkColor"][1], t["DarkColor"][2]))
	if t.has("LightColor"):
		sm.set_shader_parameter("sun", Vector3(t["LightColor"][0], t["LightColor"][1], t["LightColor"][2]))
	if t.has("RoadSpec") and t.has("RoadGloss") and not _no_road_spec:
		var a: Array = t["RoadSpec"]
		var b: Array = t["RoadGloss"]
		sm.set_shader_parameter("road_spec", Vector4(a[0], a[1], a[2], a[3]))
		sm.set_shader_parameter("road_gloss", Vector4(b[0], b[1], b[2], b[3]))
		sm.set_shader_parameter("road_spec_on", true)


# The game's exposure (fm3_exposure.gdshader): a full-screen pass over the 3D picture with the track's tone curve,
# blended by an adapted scene luminance like FM3's final pass. FM3_NO_EXPOSURE=1: off (A/B).
const EXPOSURE_W_CJ := 0.942  # CrownJewel's own W on the test grid (read from the running game): our calibration's
var _expo_mat: ShaderMaterial = null

# The final pass in the engine (2026-12-12, FM3Post: engine/modules/fm3live/fm3_post.cpp, res://static/post_*.glsl): the
# game's bloom, exposure and tone curve drawn in the place of Godot's tonemapper, from the scene before it is clipped to
# 8 bits. It also measures the scene's luminance, so the measuring view (a whole scene render 20 times a second) and the
# canvas pass go. FM3_POST=0: the canvas pass as before; FM3_POST_BLOOM=0: without the bloom.
var _post = null
var _post_lum_n := 0


static func _post_on() -> bool:
	return _ev("FM3_POST") != "0" and _ev("FM3_HDR") != "1" and _ev("FM3_NO_EXPOSURE") == "" and ClassDB.class_exists("FM3Post")


# (TrackSettings DesatPostMod / DesatLuminosity: the final pass's colour factor and its luminance weights; 2026-12-12)
func _tone_vec(key: String, dflt: Vector3) -> Vector3:
	var a = _expo_tone.get(key)
	return Vector3(a[0], a[1], a[2]) if a is Array and a.size() == 3 else dflt


func _post_setup() -> bool:
	if not _post_on():
		return false
	_post = ClassDB.instantiate("FM3Post")
	if not _post.setup(ProjectSettings.globalize_path("res://static")):
		print("world_view: final pass in the engine: ", _post.get_error())
		_post = null
		return false
	_post.set_look(float(_expo_tone.get("desat", 1.0)), float(_ev("FM3_EXPO_SSCALE")) if _ev("FM3_EXPO_SSCALE") != "" else 1.0,
		float(_ev("FM3_POST_VIEW")) if _ev("FM3_POST_VIEW") != "" else (1.0 if _ev("FM3_NO_TOE") == "" else 0.0))
	if _post.has_method("set_tint") and _ev("FM3_NO_TINT") == "":
		_post.set_tint(_tone_vec("tint", Vector3.ONE), _tone_vec("luma", Vector3(0.2126, 0.7152, 0.0722)))
	var b = _expo_tone.get("bloom")
	var on: bool = b is Array and b.size() == 3 and _ev("FM3_POST_BLOOM") != "0"
	if on:
		_post.set_bloom(true, float(b[0]), float(b[1]), 60.0 * float(b[2]))
	_post_views()
	_post_sun()
	print("world_view: the game's final pass in the engine, bloom ", b if on else "off")
	return true


# The sun's glare (2026-12-13; tools/fm3_sun.py's "Sun" in <scene>_track.json, FM3Post.set_sun, post_sun / post_glow.glsl).
# FM3_SUNFLARE=0: none. FM3_SUN_GAIN / _SIZE: factors on its strength and size, for tests.
func _post_sun() -> void:
	if _post == null or not _post.has_method("set_sun"):
		return
	var dir := _gltf_path.get_base_dir()
	var tj = JSON.parse_string(FileAccess.get_file_as_string(_gltf_path.get_basename() + "_track.json")) if FileAccess.file_exists(_gltf_path.get_basename() + "_track.json") else null
	var s = tj.get("Sun") if tj is Dictionary else null
	if not s is Dictionary or not s.has("texture") or _ev("FM3_SUNFLARE") == "0":
		_post.set_sun({}, RID())
		return
	var im := Image.load_from_file(dir + "/" + String(s["texture"]))
	if im == null:
		_post.set_sun({}, RID())
		return
	_sun_tex = ImageTexture.create_from_image(im)
	var v3 := func(a) -> Vector3: return Vector3(a[0], a[1], a[2])
	var uv: Array = s["uv"]
	_post.set_sun({"pos": v3.call(s["pos"]), "x": v3.call(s["axes"][0]), "y": v3.call(s["axes"][1]), "sphere": v3.call(s.get("sphere", s["pos"])),
		"radius": float(s.get("radius", 33.44)), "half_x": float(s["half"][0]), "half_y": float(s["half"][1]),
		"uv": PackedFloat32Array([uv[0][0], uv[0][1], uv[0][3], uv[1][0], uv[1][1], uv[1][3]]),
		"min": float(s["size"][0]), "max": float(s["size"][1]), "decay": float(s["decay"]),
		"scale": float(s["scale"]) * (float(_ev("FM3_SUN_SIZE")) if _ev("FM3_SUN_SIZE") != "" else 1.0),
		"brightness": float(s["brightness"]) * (float(_ev("FM3_SUN_GAIN")) if _ev("FM3_SUN_GAIN") != "" else 1.0)}, _sun_tex.get_rid())
	print("world_view: the sun's glare on: size %s, brightness %s, scale %s" % [s["size"], s["brightness"], s["scale"]])


var _sun_tex: ImageTexture = null


func _post_views() -> void:
	if _post == null:
		return
	var v: Array[RID] = []
	for scr in _screens:
		v.append((scr["viewport"] as Viewport).get_viewport_rid())
	if v.is_empty():
		v.append(root.get_viewport_rid())
	_post.set_views(v, v.size() / 2)


var _expo_rect: ColorRect = null
var _expo_screen_mats: Array = []  # (_expo_per_screen)
var _expo_tone := {}
var _expo_L := -1.0
var _expo_last := 0
var _expo_n := 0
var _expo_ms := 0
var _expo_live_n := 0
var _expo_dl := 1.0  # (the last update's change of L)
# (tests on a frozen game: the adapted state at once, as the frozen game has it; live_compare / live_track set it)
var _expo_instant := _ev("FM3_EXPO_INSTANT") == "1"
var _expo_old := _ev("FM3_EXPO_OLD") == "1"  # (A/B: adapt per viewer frame, from the start-up view)
var _expo_vp: SubViewport = null  # (the measuring view: the scene before the exposure pass)
var _expo_cam: Camera3D = null
var _expo_vp_drawn := false
var _expo_post := _ev("FM3_EXPO_POST") == "1"  # (A/B: L measured from the picture after the exposure pass, as until 2026-11-27)


# FM3's track fog: the track's TrackSettings <Fog> settings (<track>_track.json 'Fog', written by fm3_track_export.py),
# blended by the camera's heading each frame (_fog_update) into the global shader parameters the track shaders read
# (fm3_fog.gdshaderinc; the game's car shaders have no fog, so ours neither). FM3_NO_FOG=1: off. FM3_FOG_PASS=1: a
# full-screen pass instead (fm3_fog.gdshader: fogs the cars too).
var _fog_mat: ShaderMaterial = null
var _fog_settings := []
var _fog_mi: MeshInstance3D = null


func _setup_fog(gltf_path: String) -> void:
	if _ev("FM3_NO_FOG") != "":
		return
	var f := gltf_path.get_basename() + "_track.json"
	var t = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else null
	if not (t is Dictionary) or not (t.get("Fog") is Dictionary):
		return
	_fog_settings = (t["Fog"]["settings"] as Array).duplicate()
	_fog_settings.sort_custom(func(a, b): return float(a["angle"]) < float(b["angle"]))
	print("fog: %d settings from %s" % [_fog_settings.size(), f])
	if _ev("FM3_FOG_PASS") == "":
		return
	_fog_mat = ShaderMaterial.new()
	_fog_mat.shader = load("res://viewer/fm3_fog.gdshader")
	_fog_mat.render_priority = 127
	var q := QuadMesh.new()
	q.size = Vector2(1, 1)
	_fog_mi = MeshInstance3D.new()
	_fog_mi.mesh = q
	_fog_mi.material_override = _fog_mat
	_fog_mi.extra_cull_margin = 16384.0
	_fog_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_fog_mi.layers = 1
	root.add_child(_fog_mi)
	# (the sky dome writes no depth: the pass leaves the far plane alone, as the game's sky shader has no fog)
	for sk in _sky_nodes:
		var mi := sk as MeshInstance3D
		for si in mi.mesh.get_surface_count():
			var m = mi.get_surface_override_material(si)
			if m == null:
				m = mi.mesh.surface_get_material(si)
			if m is BaseMaterial3D:
				(m as BaseMaterial3D).depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED


# The settings for the camera's heading: each setting holds for its Angle (degrees), neighbours lerped in between.
# The heading: atan2(forward.x, forward.z) in the viewer's world (0 = +z, 90 = +x), measured on the live RoadAtlanta
# grid (four settings 30 / 170 / 270 / 305 deg, the 170 one blue): 21.5 / 19.5 / 17.8 against 24.4-27.1 for the other
# sign conventions and 29.4 / 27.1 / 26.6 without fog (2026-11-25). FM3_FOG_HEADING = "sx,sz,offset": another.
func _fog_update() -> void:
	if _cam == null or _fog_settings.is_empty():
		return
	var conv := _ev("FM3_FOG_HEADING")
	var sx := 1.0
	var sz := 1.0
	var off := 0.0
	if conv != "":
		sx = float(conv.get_slice(",", 0))
		sz = float(conv.get_slice(",", 1))
		off = float(conv.get_slice(",", 2))
	var fwd := -_cam.global_transform.basis.z
	var h := fposmod(rad_to_deg(atan2(sx * fwd.x, sz * fwd.z)) + off, 360.0)
	var n := _fog_settings.size()
	var a: Dictionary = _fog_settings[n - 1]
	var b: Dictionary = _fog_settings[0]
	for i in n:
		if float(_fog_settings[i]["angle"]) > h:
			b = _fog_settings[i]
			a = _fog_settings[(i - 1 + n) % n]
			break
		a = _fog_settings[i]
		b = _fog_settings[(i + 1) % n]
	var span := fposmod(float(b["angle"]) - float(a["angle"]), 360.0)
	var t := 0.0 if span <= 0.0 else clampf(fposmod(h - float(a["angle"]), 360.0) / span, 0.0, 1.0)
	var ca: Array = a["color"]
	var cb: Array = b["color"]
	var col := Vector3(lerpf(ca[0], cb[0], t), lerpf(ca[1], cb[1], t), lerpf(ca[2], cb[2], t))
	var nd := lerpf(float(a["near"]), float(b["near"]), t)
	var nden := lerpf(float(a["near_d"]), float(b["near_d"]), t)
	var fd := lerpf(float(a["far"]), float(b["far"]), t)
	var fden := lerpf(float(a["far_d"]), float(b["far_d"]), t)
	if _fog_mat != null:
		_fog_mat.set_shader_parameter("fog_color", col)
		_fog_mat.set_shader_parameter("near_dist", nd)
		_fog_mat.set_shader_parameter("near_density", nden)
		_fog_mat.set_shader_parameter("far_dist", fd)
		_fog_mat.set_shader_parameter("far_density", fden)
	else:
		# (the game's FogConsts: slope, offset, cap = FarDensity)
		var slope := (fden - nden) / maxf(fd - nd, 1e-3)
		RenderingServer.global_shader_parameter_set("fm3_fog_color", col)
		RenderingServer.global_shader_parameter_set("fm3_fog_k", Vector4(slope, nden - nd * slope, fden, 1.0))
		if _sw != null:
			_sw.call("set_fog", Color(col.x, col.y, col.z), Vector4(slope, nden - nd * slope, fden, 1.0))
	if _ev("FM3_FOG_LOG") != "" and _frames % 120 == 0:
		print("fog: heading %.0f between %.0f and %.0f (t %.2f)" % [h, float(a["angle"]), float(b["angle"]), t])


func _setup_exposure(gltf_path: String) -> void:
	if _ev("FM3_NO_EXPOSURE") != "":
		return
	var f := gltf_path.get_basename() + "_track.json"
	var t = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else null
	if not (t is Dictionary) or not t.has("Tone") or not (t["Tone"] is Dictionary):
		return
	_expo_tone = t["Tone"]
	var layer := CanvasLayer.new()
	layer.layer = 90
	var rect := ColorRect.new()
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_expo_mat = ShaderMaterial.new()
	_expo_mat.shader = load("res://viewer/fm3_exposure.gdshader")
	# Our picture is the game's scene (its shaders' output): the final pass runs on it as it is, then the display table.
	# (Until 2026-11-25 s_scale was W_cj / 0.9874, which made the pass a no-op on CrownJewel: the picture had been
	# calibrated against the game's displayed picture, display table included; now the table is applied here.)
	_expo_mat.set_shader_parameter("s_scale", 1.0)
	_expo_mat.set_shader_parameter("desat", float(_expo_tone.get("desat", 1.0)))
	_expo_mat.set_shader_parameter("tint", _tone_vec("tint", Vector3.ONE))
	_expo_mat.set_shader_parameter("luma", _tone_vec("luma", Vector3(0.2126, 0.7152, 0.0722)))
	_expo_mat.set_shader_parameter("display_toe", _ev("FM3_NO_TOE") == "")
	if _ev("FM3_EXPO_SSCALE") != "":
		_expo_mat.set_shader_parameter("s_scale", float(_ev("FM3_EXPO_SSCALE")))
	rect.material = _expo_mat
	if _post_setup():
		rect.free()
		layer.free()
		_expo_apply(0.73)
		print("world_view: the game's exposure on (tone %s)" % [_expo_tone])
		return
	_expo_rect = rect
	if _hdr:
		root.use_hdr_2d = true
		_expo_mat.set_shader_parameter("hdr_in", true)
	if not _expo_post:
		# The scene before this pass, for the luminance measurement, as the game's luminance pass reads its scene before
		# the final pass: a small view of the same world through a copy of the camera, drawn only when a measurement is
		# due (_exposure_update). (Measured on the picture after this pass, FM3_EXPO_POST=1 as until 2026-11-27,
		# everything above the white point was clipped: RoadAtlanta's L 0.367 where the game's is 0.400, its scene
		# clipped at W averaging 0.3666; Sebring ~3% low.)
		_expo_vp = SubViewport.new()
		_expo_vp.size = Vector2i(128, 72)
		_expo_vp.world_3d = root.find_world_3d()
		_expo_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_expo_vp.use_hdr_2d = _hdr
		_expo_cam = Camera3D.new()
		_expo_vp.add_child(_expo_cam)
		root.add_child(_expo_vp)
	layer.add_child(rect)
	root.add_child(layer)
	_expo_apply(0.73)  # (until the first measurement: CrownJewel's grid state)
	print("world_view: the game's exposure on (tone %s)" % [_expo_tone])


# The curve at blend k (0 = the dark curve, 1 = the light one): [white, black, 1/gamma, boost] as the final pass's vertex
# shader makes them (white - 0.0006, gamma x 0.9994).
func _expo_curve(k: float) -> Array:
	var d: Array = _expo_tone["dark"]
	var l: Array = _expo_tone["light"]
	var black := lerpf(d[0], l[0], k) / 255.0
	var gam := lerpf(d[1], l[1], k) * 0.9994
	var white := lerpf(d[2], l[2], k) / 255.0 - 0.0006
	var boost := lerpf(d[3], l[3], k) / 255.0
	return [white, black, 1.0 / max(gam, 0.01), boost]


func _expo_apply(k: float) -> void:
	var c := _expo_curve(k)
	_expo_mat.set_shader_parameter("white", c[0])
	_expo_mat.set_shader_parameter("black", c[1])
	_expo_mat.set_shader_parameter("gamma_inv", c[2])
	_expo_mat.set_shader_parameter("boost", c[3])
	_expo_mat.set_meta("k", k)
	if _post != null:
		_post.set_curve(c[0], c[1], c[2], c[3])


func _expo_k(lum: float) -> float:
	if _ev("FM3_EXPO_K") != "":
		return float(_ev("FM3_EXPO_K"))  # (tests: the blend forced, 2026-12-16)
	# (in the in-car views the game adapts within TrackCockpitLumLimits, lower than the track's: CrownJewel 30-117
	# against 60-117; FM3_NO_COCKPIT_LUM=1: the track's limits in-car too)
	var lim: Array = _expo_tone["cockpit_lum"] if _was_in_car and _expo_tone.has("cockpit_lum") and _ev("FM3_NO_COCKPIT_LUM") == "" else _expo_tone["lum"]
	return clampf((lum - float(lim[0]) / 255.0) * 255.0 / max(float(lim[1]) - float(lim[0]), 1.0), 0.0, 1.0)


# Every 10 frames: the picture's mean luminance (it already has the exposure pass on it: undone through the current
# curve), as the game's scene luminance L, adapted 2% a frame like the game's luminance pass (the first one taken as is).
# The display table's points (fm3_exposure.gdshader TOE: input k * 16, the last 255) and its inverse.
const TOE_PTS := [0.0, 6.0, 16.0, 32.0, 48.0, 65.0, 81.0, 98.0, 115.0, 132.0, 150.0, 167.0, 185.0, 202.0, 220.0, 238.0, 255.0]


static func _untoe(v: float) -> float:
	var o := clampf(v, 0.0, 1.0) * 255.0
	for i in 16:
		var a: float = TOE_PTS[i]
		var b: float = TOE_PTS[i + 1]
		if o <= b or i == 15:
			var x0 := float(i) * 16.0
			var x1 := 255.0 if i == 15 else float(i + 1) * 16.0
			return (x0 + (x1 - x0) * clampf((o - a) / maxf(b - a, 1e-4), 0.0, 1.0)) / 255.0
	return v


var _expo_pending := false


func _expo_read(data: PackedByteArray, w: int, h: int, fmt: int, n: int) -> void:
	_expo_pending = false
	var ifmt := -1
	match fmt:
		RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM, RenderingDevice.DATA_FORMAT_R8G8B8A8_SRGB:
			ifmt = Image.FORMAT_RGBA8
		RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT:
			ifmt = Image.FORMAT_RGBAH
		RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT:
			ifmt = Image.FORMAT_RGBAF
	if ifmt < 0 or data.size() == 0:
		return
	_expo_sum(Image.create_from_data(w, h, false, ifmt, data), n)


func _expo_sum(im: Image, n: int) -> void:
	if im == null or im.is_empty():
		return
	var ss := float(_expo_mat.get_shader_parameter("s_scale"))
	if _hdr and im.get_format() in [Image.FORMAT_RGBAH, Image.FORMAT_RGBAF]:
		# (FM3_HDR: linear values, above 1 too: each pixel to the game's gamma units first, then averaged)
		var sh := 0.0
		for y in im.get_height():
			for x in im.get_width():
				var c := im.get_pixel(x, y)
				sh += _enc_srgb(c.r) * 0.2126 + _enc_srgb(c.g) * 0.7152 + _enc_srgb(c.b) * 0.0722
		_expo_adapt(sh * ss / float(im.get_width() * im.get_height()), n)
		return
	if _ev("FM3_EXPO_PIXELS") != "1":
		# (2026-11-30, RENDERER-OPTIMIZATION.md 7: the mean colour from the image's own mip chain, its levels, mostly in the
		# engine's code: the GDScript loop read 9,216 pixels one by one every 10th frame. FM3_EXPO_PIXELS=1: the loop)
		var mm := im.duplicate() as Image
		var bpp := {Image.FORMAT_RGBA8: 4, Image.FORMAT_RGBAH: 8, Image.FORMAT_RGBAF: 16}.get(mm.get_format(), 0) as int
		if bpp > 0:
			mm.generate_mipmaps()
			# (the levels are exact box averages only while both sides halve evenly: 96 -> 48 -> 24 -> 12 -> 6 -> 3; the
			# 3 x 3 -> 1 x 1 step drops a row and a column, 2026-11-30: 0.50 for an exact 0.74. So the first odd level's
			# few pixels are averaged here)
			var lv := 0
			var w := mm.get_width()
			var h := mm.get_height()
			while lv < mm.get_mipmap_count() and w % 2 == 0 and h % 2 == 0:
				lv += 1
				w = maxi(1, w >> 1)
				h = maxi(1, h >> 1)
			var off := mm.get_mipmap_offset(lv)
			var small := Image.create_from_data(w, h, false, mm.get_format(), mm.get_data().slice(off, off + w * h * bpp))
			var s1 := 0.0
			for y in h:
				for x in w:
					var c1 := small.get_pixel(x, y)
					s1 += c1.r * 0.2126 + c1.g * 0.7152 + c1.b * 0.0722
			_expo_adapt(s1 / float(w * h) * ss, n)
			return
	var sum := 0.0
	for y in im.get_height():
		for x in im.get_width():
			var c := im.get_pixel(x, y)
			sum += c.r * 0.2126 + c.g * 0.7152 + c.b * 0.0722
	_expo_adapt(sum * ss / float(im.get_width() * im.get_height()), n)


# (frames between exposure measurements; FM3_EXPO_EVERY: tests of the frame pacing, 2026-11-30: each one draws the
# measuring view, the whole scene again)
var EXPO_EVERY := int(_ev("FM3_EXPO_EVERY")) if _ev("FM3_EXPO_EVERY") != "" else 10
var EXPO_HZ := float(_ev("FM3_EXPO_HZ")) if _ev("FM3_EXPO_HZ") != "" else 20.0


func _exposure_update() -> void:
	if _expo_mat == null or _frames < 3 or _frames == _expo_last:
		return
	# (every 10 frames, or every 0.2 s on a slow viewer: at the 1-2 fps of the live tests 10 frames took 5-10 s, and a
	# picture could be saved on the start-up view's exposure, 10 levels off)
	# (2026-12-09) and at most EXPO_HZ times a second (default 20; FM3_EXPO_HZ, 0 = by frames alone): every 10 frames
	# was 40 measurements a second at 400 fps, each a whole scene render (single in-car, the view off entirely: +4 %);
	# the adaptation is by time (_expo_adapt), so the rate does not change how fast it adapts
	if _post != null:
		var l: Vector2 = _post.get_luminance()
		if int(l.y) != _post_lum_n:
			_post_lum_n = int(l.y)
			_expo_adapt(l.x, 0)  # (by time alone: a new value every frame or two)
			_expo_last = _frames
		return
	var since_ms_ := Time.get_ticks_msec() - _expo_ms
	if (_frames - _expo_last < EXPO_EVERY or (EXPO_HZ > 0.0 and since_ms_ < 1000.0 / EXPO_HZ)) and since_ms_ < 200:
		return
	var n := _frames - _expo_last
	_expo_last = _frames
	var sum := 0.0
	if _expo_vp != null:
		# (the scene before the exposure pass, from the measuring view drawn at the last update; then the next one asked
		# for, through the camera as it is now. The game's units: the pass's s_scale)
		if _expo_vp_drawn:
			var rd := RenderingServer.get_rendering_device()
			var rid := RenderingServer.texture_get_rd_texture(_expo_vp.get_texture().get_rid()) if rd != null else RID()
			if _ev("FM3_EXPO_SYNC") != "1" and rd != null and rid.is_valid():
				# (asynchronous: get_image() waited for the render thread every measurement, a stall with Godot's
				# separate render thread; the data arrives a frame or two later, _expo_read)
				if _expo_pending:
					return
				var tf := rd.texture_get_format(rid)
				_expo_pending = true
				rd.texture_get_data_async(rid, 0, _expo_read.bind(tf.width, tf.height, tf.format, n))
			else:
				var im := _expo_vp.get_texture().get_image()
				_expo_sum(im, n)
		var cam := root.get_camera_3d()
		if cam != null:
			_expo_cam.global_transform = cam.global_transform
			_expo_cam.fov = cam.fov
			_expo_cam.near = cam.near
			_expo_cam.far = cam.far
			_expo_cam.keep_aspect = cam.keep_aspect
			_expo_cam.cull_mask = ((cam.cull_mask & ~SUN_MAIN_LAYER) | SUN_AUX_LAYER if _sun_layers_on else cam.cull_mask) & ~HUD_MIRROR_LAYER  # (the shadowless sun)
			_expo_cam.environment = cam.environment
			_expo_cam.attributes = cam.attributes
			_expo_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
			_expo_vp_drawn = true
		return
	var img := root.get_texture().get_image()
	if img == null:
		return
	img.resize(64, 36, Image.INTERPOLATE_BILINEAR)
	var toe_on := bool(_expo_mat.get_shader_parameter("display_toe"))
	for y in 36:
		for x in 64:
			var c := img.get_pixel(x, y)
			if toe_on:
				# (the display table undone per pixel: the picture's values before it)
				c = Color(_untoe(c.r), _untoe(c.g), _untoe(c.b))
			sum += c.r * 0.2126 + c.g * 0.7152 + c.b * 0.0722  # (the luminance pass's pc0: Rec. 709)
	var y_out := sum / (64.0 * 36.0)
	var k := float(_expo_mat.get_meta("k", 0.73))
	var cur := _expo_curve(k)
	# out = Y * t(0.9874 Y) / max(0.9874 Y, 0.1) + boost: solve for Y (a few fixed-point steps)
	var y_s := y_out
	for i in 4:
		var yp := y_s * 0.9874
		var wb := maxf(cur[0] - cur[1], 1e-4)
		var x := maxf((yp - cur[1]) / wb, maxf((0.1 - cur[1]) / wb, 0.0))
		var f := pow(maxf(x, 1e-6), cur[2]) / maxf(yp, 0.1)
		y_s = maxf(y_out - cur[3], 0.0) / maxf(f, 1e-4)
	_expo_adapt(y_s, n)


# The adapted luminance from this measurement of the scene's (y_s, the game's units) and the curve it selects.
func _expo_adapt(y_s: float, n: int) -> void:
	var l_before := _expo_L
	if _expo_L < 0.0 or _expo_instant:
		_expo_L = y_s
	else:
		# (the game adapts by the track's ToneMapeDelay a game frame (MapleValley's 0.02 = the 2% measured; CrownJewel
		# 0.05, Tsukuba 1 = at once), at 60 a second: by time here, so a slow viewer adapts as fast as the game)
		var dt := float(Time.get_ticks_msec() - _expo_ms) / 1000.0
		var steps := float(n) if _expo_old else clampf(dt * 60.0, float(n), 600.0)
		var keep := 1.0 - clampf(float(_expo_tone.get("delay", 0.02)), 0.0, 1.0)
		_expo_L += (1.0 - pow(keep, steps)) * (y_s - _expo_L)
	_expo_ms = Time.get_ticks_msec()
	_expo_dl = absf(_expo_L - l_before) if l_before >= 0.0 else 1.0
	_expo_apply(_expo_k(_expo_L))
	_expo_n += 1
	if _live_packets > 0:
		_expo_live_n += 1
	if _expo_n % (5 if _post == null else 500) == 1:
		print("world_view: exposure: L %.4f (frame %.4f) k %.3f W %.4f" % [_expo_L, y_s, _expo_k(_expo_L), _expo_curve(_expo_k(_expo_L))[0]])


# The viewer's picture as shown (the exposure pass's alpha carries a measurement: dropped).
func _root_picture() -> Image:
	var img := root.get_texture().get_image()
	# (2026-12-03: with FM3_HDR the image can come back as 8-bit but still linear: encoded whenever _hdr is on; before,
	# only float formats were, and every HDR picture saved / compared was the linear values, far too dark: road 20 vs 77)
	if _hdr or img.get_format() in [Image.FORMAT_RGBAH, Image.FORMAT_RGBAF]:
		# (FM3_HDR: the window's picture is linear: to sRGB as the screen shows it)
		var out := Image.create(img.get_width(), img.get_height(), false, Image.FORMAT_RGB8)
		for y in img.get_height():
			for x in img.get_width():
				var c := img.get_pixel(x, y)
				out.set_pixel(x, y, Color(_enc_srgb(c.r), _enc_srgb(c.g), _enc_srgb(c.b)))
		return out
	img.convert(Image.FORMAT_RGB8)
	return img


static func _enc_srgb(x: float) -> float:
	x = maxf(x, 0.0)
	return x * 12.92 if x < 0.0031308 else 1.055 * pow(x, 1.0 / 2.4) - 0.055


# The track the game loads ("FM3T", 2026-11-27, FM3-ReGPU live_camera.cpp: the last Media/Tracks folder it opened a file
# in, about once a second): when it is another track than this scene's and <track>.gltf is built beside this scene
# (tools/build_track.ps1 names scenes by the track folder, lower case), the viewer starts again on that scene (the same
# arguments, that --gltf) and quits. Seen twice in a row first (a stray file open does not move it). The layout
# (Ribbon_NN): switched in place when the scene holds it (_layout_apply), else <track>_NN.gltf. FM3_FOLLOW_TRACK=0: off.
var _track_seen := ""

# Layouts as overlays (2026-12-04 night, tools/fm3_track_export.py): a track scene holds every layout's instances, props
# and crowd; a material's extras fm3_layouts = the mask of the layouts (bit NN = Ribbon_NN) that place its mesh (none:
# all). <scene>_layouts.json {default, layouts}. Shown: --layout N, else FM3_LAYOUT, else the default; live, the race's
# layout (the FM3T stream's ribbon) is switched in place. Each layout's shade map: <scene>_L<NN>_shade.json.
var _layout_arg := -1
var _layout := -1
var _layout_default := -1
var _layout_list := []
var _layout_nodes := []  # [MeshInstance3D, mask]


func _layouts_init(gltf_path: String) -> void:
	_layout_list = []
	_layout_default = -1
	_layout = -1
	var lj := gltf_path.get_basename() + "_layouts.json"
	if not FileAccess.file_exists(lj):
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string(lj))
	if not j is Dictionary:
		return
	for v in j.get("layouts", []):
		_layout_list.append(int(v))
	_layout_default = int(j.get("default", _layout_list[0] if _layout_list.size() else 0))
	var want := _layout_default
	if _ev("FM3_LAYOUT").is_valid_int():
		want = int(_ev("FM3_LAYOUT"))
	if _layout_arg >= 0:
		want = _layout_arg
	_layout_apply(want)


func _layout_apply(n: int) -> void:
	_layout = n
	if _anim != null:
		_anim.layout(n)
	var shown := 0
	for e in _layout_nodes:
		var mi := e[0] as MeshInstance3D
		if is_instance_valid(mi):
			mi.visible = (int(e[1]) >> n) & 1 == 1
			shown += int(mi.visible)
			if _crowd_built and not _crowd_nodes.is_empty() and _crowd_sd <= 0.0 and String(mi.name).begins_with("crowd_people"):
				mi.visible = false  # (the 3D crowd stands in for the cards)
	_shade_loaded = false  # (the layout's own shade map, at the next update)
	if _crowd_built:  # (the layout's own people, when it has its own)
		var jf := _gltf_path.get_basename() + "_L%02d_crowd.json" % n
		if not FileAccess.file_exists(jf):
			jf = _gltf_path.get_basename() + "_crowd.json"
		if jf != _crowd_json:
			for c in _crowd_nodes:
				if is_instance_valid(c):
					(c as Node).queue_free()
			_crowd_nodes.clear()
			_crowd_sets.clear()
			_crowd_gpu.clear()
			_crowd3d()
	_static_hidden()
	print("world_view: layout %d of %s: %d of %d layout meshes shown" % [n, str(_layout_list), shown, _layout_nodes.size()])
	if _merge_setting() in ["1", "2"] and _merge_done:
		_merge_baked()  # (TRACK-MERGE.md: the merged meshes made again for the layout now shown)
var _track_count := 0
var _track_logged := {}


# The race's lap total for the HUD (2026-11-28): the layout's counts from the game's database (tools/fm3_lapcounts.py
# -> out/world/lapcounts.json): the career races' count when they all agree on that layout, else the Free Play
# quick-race count (the race's mode is not streamed). -1 = not known.
var _lap_total := -1
var _lap_counts = null


func _lap_total_for(track: String, ribbon: String) -> void:
	_ai_line_for(track, ribbon)
	if _lap_counts == null:
		var f := _gltf_path.get_base_dir().path_join("lapcounts.json")
		_lap_counts = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else {}
	if not _lap_counts is Dictionary:
		return
	var e = (_lap_counts as Dictionary).get(track.to_lower(), {}).get(str(int(ribbon)) if ribbon.is_valid_int() else ribbon, null)
	if not e is Dictionary:
		return
	var career: Array = e.get("career", [])
	var t := int(career[0]) if career.size() == 1 else int(e.get("quick", -1))
	if t != _lap_total:
		_lap_total = t
		print("world_view: %s ribbon %s: %d laps (quick race %s, career %s)" % [track, ribbon, t, e.get("quick"), career])


# The HUD map's outline from the start (2026-11-30): the layout's AI line, Media/AI/Tracks/<track>_<NN>.geo
# (tools/fm3_ailines.py -> out/world/ailines.json, glTF x / z), instead of a lap driven first.
var _ai_lines = null
var _ai_outline := []
var _ai_key := ""


func _ai_line_for(track: String, ribbon: String) -> void:
	if _ai_lines == null:
		var f := _gltf_path.get_base_dir().path_join("ailines.json")
		_ai_lines = JSON.parse_string(FileAccess.get_file_as_string(f)) if FileAccess.file_exists(f) else {}
	if not _ai_lines is Dictionary or not ribbon.is_valid_int():
		return
	var base := "%s_%02d" % [track.to_lower(), int(ribbon)]
	for k in [base, base + "_r"]:
		if (_ai_lines as Dictionary).has(k) and k != _ai_key:
			_ai_key = k
			_ai_outline = (_ai_lines as Dictionary)[k]
			print("world_view: HUD map from the AI line %s (%d points)" % [k, _ai_outline.size()])
			return


func _live_track(track: String, ribbon: String) -> void:
	if track == "" or _gltf_path == "" or _ev("FM3_FOLLOW_TRACK") == "0":
		return
	var want := _gltf_path.get_base_dir().path_join(track.to_lower() + ".gltf")
	var swapped := false  # (2026-12-17: a swapped scene is shown whatever layout the game races in its slot)
	# (2026-12-16, imported tracks in the live race) FM3_TRACK_SWAP=<the game's track>=<a scene in out/imports/world or out/world>[,...] (lowercase, e.g.
	# lagunaseca=lagunaseca_fm2, FM2-IMPORT.md): that scene shown for the game's track, which it must share the world with
	for pair_ in _ev("FM3_TRACK_SWAP").split(",", false):
		if pair_.get_slice("=", 0).strip_edges().to_lower() == track.to_lower():
			# (2026-12-16) other games' scenes live apart from FM3's, in out/imports/world (the imports stay optional)
			want = _gltf_path.get_base_dir().path_join("../imports/world/%s.gltf" % pair_.get_slice("=", 1).strip_edges()).simplify_path()
			if not FileAccess.file_exists(want):
				want = _gltf_path.get_base_dir().path_join(pair_.get_slice("=", 1).strip_edges() + ".gltf")
			if want.get_file() == _gltf_path.get_file():
				return
			swapped = true
	# (2026-12-05, the user's Ladera race: ribbon 14) the reversed layouts Ribbon_10..19 have no .pvs of their own: the
	# track of Ribbon_0N (their own CollObjs / cameras are not in the scenes yet). The scene's layout is N - 10 then
	if ribbon.is_valid_int() and int(ribbon) >= 10 and int(ribbon) < 20:
		ribbon = "%02d" % (int(ribbon) - 10)
	# (2026-11-30) the race's own layout when built as <track>_<NN>.gltf (tools/build_track.ps1 -Ribbon NN -OutName
	# <track>_NN), else the track's one scene as before (built for one layout: CrownJewel's 04). (2026-12-04 night) a
	# track scene that holds the race's layout (<track>_layouts.json) wins: the layout is switched in place
	if ribbon.is_valid_int() and not swapped:
		var per := _gltf_path.get_base_dir().path_join("%s_%02d.gltf" % [track.to_lower(), int(ribbon)])
		var lj := want.get_basename() + "_layouts.json"
		var lays = JSON.parse_string(FileAccess.get_file_as_string(lj)) if FileAccess.file_exists(lj) else null
		var has_it: bool = lays is Dictionary and (lays.get("layouts", []) as Array).has(float(int(ribbon)))
		if not has_it and FileAccess.file_exists(per):
			want = per
	if want.get_file() == _gltf_path.get_file():
		_track_count = 0
		if ribbon.is_valid_int() and int(ribbon) != _layout and _layout_list.has(int(ribbon)):
			print("world_view: the game races layout %s of %s" % [ribbon, track])
			_layout_apply(int(ribbon))
		return
	_track_count = _track_count + 1 if track == _track_seen else 1
	_track_seen = track
	if not FileAccess.file_exists(want):
		if not _track_logged.has(track):
			_track_logged[track] = true
			print("world_view: the game loads %s (ribbon %s): no %s built (tools/build_track.ps1 -Track %s)" % [track, ribbon, want, track])
		return
	if _track_count < 2:
		return
	if _ev("FM3_GODOT_INPROC") == "1":
		# (2026-12-05, Godot inside fm3.exe: no new process to start (it would be the game's exe again) and LibGodot
		# 4.7 makes one instance per process: the scene stays until the viewer switches scenes in place (open))
		if not _track_logged.has("inproc:" + want):
			_track_logged["inproc:" + want] = true
			print("world_view: the game loads %s (ribbon %s): in the game's process the viewer cannot start again on %s; stays on this scene" % [track, ribbon, want])
		return
	var user := Array(OS.get_cmdline_user_args())
	var gi := user.find("--gltf")
	while gi >= 0:
		user.remove_at(gi)
		user.remove_at(gi)
		gi = user.find("--gltf")
	user = ["--gltf", want] + user
	# (2026-12-05, one window: the new viewer opens where this one is, at its size and mode: Godot's own --position /
	# --fullscreen / --maximized (the old ones dropped) and the viewer's --size)
	var eng := Array(OS.get_cmdline_args())
	for opt in ["--position", "--resolution"]:
		var oi := eng.find(opt)
		while oi >= 0:
			eng.remove_at(oi)
			if oi < eng.size():
				eng.remove_at(oi)
			oi = eng.find(opt)
	for flag in ["--fullscreen", "--maximized", "-f", "-m"]:
		eng.erase(flag)
	var li_ := eng.find("--log-file")  # (its own log: two viewers writing one file lost the user's session log)
	if li_ >= 0 and li_ + 1 < eng.size():
		eng[li_ + 1] = String(eng[li_ + 1]).get_basename().split("-20")[0] + "-" + Time.get_datetime_string_from_system().replace(":", "") + ".log"
	var mode_ := DisplayServer.window_get_mode()
	if mode_ == DisplayServer.WINDOW_MODE_FULLSCREEN or mode_ == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN:
		eng.append("--fullscreen")
	elif mode_ == DisplayServer.WINDOW_MODE_MAXIMIZED:
		eng.append("--maximized")
	else:
		var wp := DisplayServer.window_get_position()
		var ws := DisplayServer.window_get_size()
		eng.append_array(["--position", "%d,%d" % [wp.x, wp.y]])
		var si := user.find("--size")  # (the viewer's own --size sets the window: the current one)
		if si >= 0 and si + 1 < user.size():
			user[si + 1] = "%dx%d" % [ws.x, ws.y]
		else:
			user.append_array(["--size", "%dx%d" % [ws.x, ws.y]])
	var args := eng + ["--"] + user
	print("world_view: the game loads %s (ribbon %s): starting again on %s" % [track, ribbon, want])
	OS.create_process(OS.get_executable_path(), PackedStringArray(args))
	quit(0)


# The game's own frames in this window while the game is in its menus (2026-11-27, with the game's stage B: FM3-ReGPU
# src/hooks/stage_b.cpp turns on ReGPU's frame feed, REGPU_FRAME_FEED, a memory-mapped file: 64-byte header 'FM3F',
# version, sequence (odd while written), width, height, tag (bits 0-7 the game's renderer scenario, 0 = front end,
# 1 = race; bit 8 stage B active; bit 31 set by the game), then RGBA8 rows). The game's frame is shown unless stage B is
# active (a race: this viewer draws it); a feed that stops changing keeps its last frame up (loading screens).
# FM3_GAME_FEED=<file> (default: ../FM3-ReGPU recomp/out/run/frame_feed.bin beside this folder), FM3_GAME_FEED=0: off.
var _feed_path := ""
var _feed_layer: CanvasLayer = null
var _feed_rect: TextureRect = null
var _feed_tex: ImageTexture = null
var _feed_seq := -1
# (the feed file outlives the game: a boot without stage B never rewrites it, and the viewer showed the last boot's
# menu frame over the race (2026-11-27 ~21:45, live_compare after the round trip). Its frames count only once the
# sequence has moved since the viewer's first read: the running game wrote them)
var _feed_first_seq := -2
var _feed_live := false
var _feed_ms := 0
var _feed_tag := 0
var _feed_hold_ms := -100000  # (msec of the last frame the game tagged as held, bit 9)
var _feed_same := 0  # (reads in a row without a new frame: with the 2 s, a stalled viewer does not hide the feed)
var _feed_key := Color(0.36, 0.36, 0.36)  # (a stage B race: the game's undrawn grey, keyed out)
var _feed_key_mat: ShaderMaterial = null
var _feed_mode := 0  # 0 the viewer's race, 1 the game's frames (menus), 2 the race under the game's HUD / menus


func _game_feed_update() -> void:
	if _live_port <= 0 or _feed_path == "-":
		return
	if _feed_path == "":
		var e := _ev("FM3_GAME_FEED")
		if e == "0":
			_live_port_feed_off()
			return
		_feed_path = e if e != "" else ProjectSettings.globalize_path("res://").path_join("../../../FM3-ReGPU recomp/out/run/frame_feed.bin").simplify_path()
		print("world_view: the game's frames from ", _feed_path)
	var t0 := Time.get_ticks_usec()
	_game_feed_read()
	var dt := Time.get_ticks_usec() - t0
	_feed_us_sum += dt
	_feed_us_max = maxi(_feed_us_max, dt)
	_feed_us_n += 1
	if Time.get_ticks_msec() - _feed_us_ms > 5000:
		print("world_view: game feed: %.2f ms a read on average, %.2f ms at most (%d reads; header %.3f ms, header + picture %.3f ms a read)" % [_feed_us_sum / 1000.0 / maxi(_feed_us_n, 1), _feed_us_max / 1000.0, _feed_us_n,
			_feed_split[0] / 1000.0 / maxi(_feed_us_n, 1), _feed_split[1] / 1000.0 / maxi(_feed_us_n, 1)])
		_feed_split = [0, 0]
		_feed_us_ms = Time.get_ticks_msec()
		_feed_us_sum = 0
		_feed_us_max = 0
		_feed_us_n = 0


var _feed_us_sum := 0
var _feed_us_max := 0
var _feed_us_n := 0
var _feed_us_ms := 0


# The race runs (the viewer's HUD in a stage B race): started, its clock moved in the last half second (it stands still
# while the game pauses or loads, and after the finish) and not all laps done.
func _race_running() -> bool:
	# (v10: the HUD's race time moving, which stops at the finish; the physics clock runs on from the race's load)
	var moved_ms := _race_hud_ms if _race_hud_valid else _race_clock_ms
	return _race_started and Time.get_ticks_msec() - moved_ms < 500 \
		and not (_lap_total > 0 and _race_laps > _lap_total)


# (2026-12-07) While the race runs with the viewer's HUD the game's frame is neither shown nor read (its header only):
# FM3 (in this process, stage_b.cpp) then leaves out the game's draws, FM3_GAME_DRAWS_UNUSED=1 in the process's
# environment (read there 4 times a second). Paused, before the start and after the finish it draws again; its first
# frames after that may be undrawn, so pictures are taken again 400 ms after. FM3_DRAWS_SKIP=0 (FM3's side): never.
var _game_draws_unused := false
var _draws_resume_ms := -100000


func _game_draws_update() -> void:
	if _live_port <= 0:
		return
	var unused := _race_running() and _ev("FM3_GAME_HUD") != "1" and _ev("FM3_FEED_LIGHT") != "0"
	if unused == _game_draws_unused:
		return
	_game_draws_unused = unused
	OS.set_environment("FM3_GAME_DRAWS_UNUSED", "1" if unused else "0")
	if not unused:
		_draws_resume_ms = Time.get_ticks_msec()
	print("world_view: the game's draws %s" % ("unused (left out by FM3)" if unused else "used again"))


var _feed_split := [0, 0]  # (us: the header, the header and picture; the feed's log line)
var _feed_file: FileAccess = null  # (kept open: opening it every frame was most of the feed's 0.3 ms a frame)
var _feed_read_us := 0


func _game_feed_read() -> void:
	# (2026-12-06) The feed comes at most 60 times a second: its header read at most every 4 ms, through one open handle
	# (FM3_FEED_REOPEN=1: opened for every read, as before)
	var now_us := Time.get_ticks_usec()
	if now_us - _feed_read_us < 4000 and _ev("FM3_FEED_REOPEN") != "1":
		return
	_feed_read_us = now_us
	if _feed_file == null or _ev("FM3_FEED_REOPEN") == "1":
		_feed_file = FileAccess.open(_feed_path, FileAccess.READ)
	var f := _feed_file
	if f != null:
		f.seek(0)
	var tq0_ := Time.get_ticks_usec()
	# (a read that catches the game mid-write, or no file, keeps what is shown: the menus' frames flickered to the
	# viewer's own scene on every such read)
	var show := _feed_mode == 1
	var overlay := _feed_mode == 2
	if f != null and f.get_length() >= 64:
		var magic := f.get_32()
		f.get_32()
		var seq := f.get_32()
		var w := f.get_32()
		var h := f.get_32()
		var tag := f.get_32()
		f.seek(40)
		var fdraws := f.get_32()  # (ReGPU 2026-12-05: the game's draws a frame; 0 from older builds)
		_feed_split[0] += Time.get_ticks_usec() - tq0_
		if (tag & 0x200) != 0:
			# (stage B held by the game for a moment (damage / parts probes): its frames show its own world, not a HUD
			# over grey; the last overlay stays, also for 0.3 s after: the feed's copies lag a frame or two)
			_feed_hold_ms = Time.get_ticks_msec()
		var held := Time.get_ticks_msec() - _feed_hold_ms < 300
		if magic == 0x46334D46 and _feed_first_seq == -2:
			_feed_first_seq = seq
		if magic == 0x46334D46 and seq != _feed_first_seq and not _feed_live:
			_feed_live = true
			print("world_view: the game feed is live (sequence %d -> %d)" % [_feed_first_seq, seq])
		if magic == 0x46334D46 and _feed_live and seq % 2 == 0 and w > 0 and h > 0 and w <= 1280 and h <= 1440 and not held:
			_feed_same = 0 if seq != _feed_seq else _feed_same + 1
			# (2026-12-05) While a stage B race runs the game's frame is not shown (the viewer's HUD): its header only (the
			# tag, the game's draws), not the 1280 x 720 picture read and uploaded ~60 times a second (~0.5 ms a frame);
			# paused, in menus or with FM3_GAME_HUD=1 the picture as before. FM3_FEED_LIGHT=0: always the picture.
			var light_ := (tag & 0x100) != 0 and _race_running() and _ev("FM3_GAME_HUD") != "1" \
				and _ev("FM3_FEED_LIGHT") != "0" and _feed_tex != null
			if seq != _feed_seq and light_:
				_feed_seq = seq
				_feed_ms = Time.get_ticks_msec()
				_feed_tag = tag
				_feed_draws = fdraws
			elif seq != _feed_seq and Time.get_ticks_msec() - _draws_resume_ms >= 400:
				f.seek(64)
				var px := f.get_buffer(w * h * 4)
				f.seek(8)
				if f.get_32() == seq and px.size() == w * h * 4:
					var img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, px)
					if _feed_tex == null or _feed_tex.get_width() != w or _feed_tex.get_height() != h:
						_feed_tex = ImageTexture.create_from_image(img)
					else:
						_feed_tex.update(img)
					_feed_seq = seq
					_feed_ms = Time.get_ticks_msec()
					_feed_tag = tag
					if (tag & 0x100) != 0:
						# (only a mid grey can be the undrawn scene; followed gradually, so a fade's white frame does not take it)
						var k := _feed_key_colour(img)
						var kl := (k.r + k.g + k.b) / 3.0
						if kl > 0.15 and kl < 0.7 and absf(k.r - kl) + absf(k.g - kl) + absf(k.b - kl) < 0.06:
							_feed_key = _feed_key.lerp(k, 0.3)
						# (2026-12-05, the user's photo-mode shots: "the mountain is see-through": in photo mode the game draws its
						# own world with stage B on (its photo renderer is not the race's scene steps), and keyed on the grey
						# its pale rock let the viewer's picture through in shards. Then shown whole, as a menu frame: the test
						# below (world_). By colour alone Montserrat's grey rock read as undrawn. FM3_FEED_WORLD=0: keyed always)
						_feed_grey = lerpf(_feed_grey, _feed_grey_share(img), 0.5)
						_feed_draws = fdraws
			# (the game's last frame stays up while it shows nothing new: loading screens hold for seconds, and the
			# viewer's own scene behind them means nothing; only a stage B race hides it)
			# (photo mode: the renderer's front-end setup (tag scenario 0) after the race started, and almost none of the
			# undrawn grey. Not by the game's draws: photo mode draws its world once into a still and then shows it with
			# ~320 draws a frame, as the HUD. The pause menu runs in the race setup (scenario 1), the pre-race screens
			# before the start: both stay keyed, where the grey share alone flipped them, their vignettes darkening it)
			var world_ := (_feed_tag & 0x100) != 0 and (_feed_tag & 0xFF) == 0 and _race_started and _feed_grey < 0.08 				and _ev("FM3_FEED_WORLD") != "0"
			show = _feed_tex != null and (_feed_tag & 0x80000000) != 0 and ((_feed_tag & 0x100) == 0 or world_)
			# In a stage B race the game's frame is its HUD and menus (pre-race, pause, results) over a flat grey (its
			# undrawn scene): laid over the viewer's race with that grey keyed out, and the viewer's own HUD set aside.
			# (2026-12-05, the user: Godot's HUD) While the race runs (_race_running) the viewer's HUD instead, the game's
			# frame left out; paused, before the start and after the finish the game's frame (its menus) as before.
			# FM3_GAME_HUD=1: the game's frame always (as before), =0: never.
			var gh_ := _ev("FM3_GAME_HUD")
			overlay = _feed_tex != null and (_feed_tag & 0x80000000) != 0 and (_feed_tag & 0x100) != 0 \
				and gh_ != "0" and (gh_ == "1" or not _race_running()) and Time.get_ticks_msec() - _feed_ms < 1000 and not world_ \
				and Time.get_ticks_msec() - _draws_resume_ms >= 400
	_feed_split[1] += Time.get_ticks_usec() - tq0_
	if (show or overlay) and _feed_layer == null:
		_feed_layer = CanvasLayer.new()
		_feed_layer.layer = 200  # (over the exposure pass and the HUD)
		var bg := ColorRect.new()
		bg.color = Color.BLACK
		bg.set_anchors_preset(Control.PRESET_FULL_RECT)
		_feed_layer.add_child(bg)
		_feed_rect = TextureRect.new()
		_feed_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
		_feed_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_feed_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_feed_layer.add_child(_feed_rect)
		root.add_child(_feed_layer)
	if _feed_layer != null:
		var on := show or overlay
		if on:
			_feed_rect.texture = _feed_tex
			# (Controls under a CanvasLayer get no size from their anchors here: the window's)
			for c in _feed_layer.get_children():
				(c as Control).position = Vector2.ZERO
				(c as Control).size = root.get_visible_rect().size
			(_feed_layer.get_child(0) as Control).visible = show  # (the black behind: menus only)
			if overlay:
				if _feed_key_mat == null:
					_feed_key_mat = ShaderMaterial.new()
					var sh := Shader.new()
					sh.code = """shader_type canvas_item;
uniform vec3 key = vec3(0.36);
// The game's frame = its undrawn grey (key) under its HUD and menus. A grey darker than the key is a black layer over
// it at that opacity (the pre-race menu's vignette, the HUD's dark panels): drawn as black at that alpha. Anything
// else (text, icons, colour) is opaque by its distance from the key.
void fragment() {
	vec4 c = texture(TEXTURE, UV);
	float lk = max(dot(key, vec3(1.0 / 3.0)), 1e-3);
	float lp = dot(c.rgb, vec3(1.0 / 3.0));
	float chroma = distance(c.rgb, vec3(lp));
	float d = distance(c.rgb, key);
	if (chroma < 0.035 && lp < lk) {
		float a = clamp(1.0 - lp / lk, 0.0, 1.0);
		COLOR = vec4(0.0, 0.0, 0.0, a < 0.04 ? 0.0 : a);
	} else {
		COLOR = vec4(c.rgb, smoothstep(0.025, 0.07, d));
	}
}"""
					_feed_key_mat.shader = sh
				_feed_key_mat.set_shader_parameter("key", Vector3(_feed_key.r, _feed_key.g, _feed_key.b))
				_feed_rect.material = _feed_key_mat
			else:
				_feed_rect.material = null
		if _hud != null:
			_hud.visible = not overlay
		# (2026-12-05, one window: the game reads the mouse through this window; while a stage B race runs the mouse turns
		# its camera, as in the game's own window, and the arrow is hidden; in menus it points)
		var hide_arrow := (_feed_tag & 0x100) != 0 and not overlay and not show
		if hide_arrow != _arrow_hidden:
			_arrow_hidden = hide_arrow
			Input.mouse_mode = Input.MOUSE_MODE_HIDDEN if hide_arrow else Input.MOUSE_MODE_VISIBLE
		var mode := 2 if overlay else (1 if show else 0)
		if _feed_layer.visible != on or mode != _feed_mode:
			_feed_layer.visible = on
			_feed_mode = mode
			# (the game's frames cover the window: the viewer's 3D scene is not drawn meanwhile; it took the viewer down to
			# ~20 frames a second behind the menus and the pre-race orbit)
			root.disable_3d = mode == 1 or not _screens.is_empty()
			# (and the live reflection cube's six views of the scene, which drew on behind it: the viewer stayed at ~30
			# frames a second while showing the game's menus)
			var cube_mode := SubViewport.UPDATE_ALWAYS if _live_cube_faces >= 6 else SubViewport.UPDATE_ONCE
			for vp_ in _live_cube_vps:
				(vp_ as SubViewport).render_target_update_mode = SubViewport.UPDATE_DISABLED if mode == 1 else cube_mode
			print("world_view: %s (game feed tag %X)" % [["drawing the race", "the game's own frames (its menus)", "drawing the race under the game's HUD and menus (key %s)" % _feed_key][mode], _feed_tag])


# The colour of the game's undrawn scene in a stage B race (the most common one on a sparse grid: the HUD covers little;
# a pause menu's darkening moves it, and the key with it).
var _feed_grey := 1.0  # the share of the game's frame in its undrawn grey (smoothed; stage B; the log only)
var _feed_draws := 0  # the game's draws a frame at the last feed frame (ReGPU header +40)


# The share of a 16 x 10 grid of the game's frame within a step of the key grey (the undrawn scene).
func _feed_grey_share(img: Image) -> float:
	var n := 0
	var hit := 0
	for y in range(img.get_height() / 20, img.get_height(), img.get_height() / 10):
		for x in range(img.get_width() / 32, img.get_width(), img.get_width() / 16):
			var c := img.get_pixel(x, y)
			n += 1
			if absf(c.r - _feed_key.r) + absf(c.g - _feed_key.g) + absf(c.b - _feed_key.b) < 0.05:
				hit += 1
	return float(hit) / float(maxi(n, 1))


func _feed_key_colour(img: Image) -> Color:
	# (the lightest neutral grey seen at least 3 times on a 16 x 10 grid: the game's overlays only darken its undrawn
	# scene (the HUD's panels, the pre-race menu's and the countdown's vignettes), so the undrawn grey is the lightest
	# common one; until 2026-11-27 the most common one, which in the countdown was the vignette's darkened edge: the
	# undrawn centre then covered the race as a grey ellipse, the user's "countdown vignettes off")
	var counts := {}
	var colours := {}
	for y in range(img.get_height() / 20, img.get_height(), img.get_height() / 10):
		for x in range(img.get_width() / 32, img.get_width(), img.get_width() / 16):
			var c := img.get_pixel(x, y)
			var l := (c.r + c.g + c.b) / 3.0
			if l < 0.15 or l > 0.7 or absf(c.r - l) + absf(c.g - l) + absf(c.b - l) > 0.06:
				continue
			var q := int(l * 63.0)
			counts[q] = int(counts.get(q, 0)) + 1
			colours[q] = c
	var key := _feed_key
	var best := -1
	for q in counts:
		if int(counts[q]) >= 3 and int(q) > best:
			best = int(q)
			key = colours[q]
	return key


func _live_port_feed_off() -> void:
	_feed_path = "-"


func _cars_pending() -> bool:
	if _expo_mat != null and _live_port > 0 and (_expo_live_n < 3 or _expo_dl > 0.002) and _ev("FM3_SHOT_NOW") != "1":
		# (and the exposure: settled on the game's view, not the start-up camera's; the readback lags the curve by a
		# frame or two, so L converges over several updates: RoadAtlanta 0.41 -> 0.395 -> .. 0.362)
		return true
	if not _library_queue.is_empty():
		return true
	if not _car_attached:
		# (the cars not attached yet: on a 400 MB scene (Catalunya) the viewer still ran at 1 fps when live_track asked for
		# its picture, and the cars attached right after it; with a live stream, wait for them too)
		return _live_port > 0
	for c in _cars:
		if not _cars_with_parts.has(c) and not _library_tried.has(c):
			return true
	# (and the game's liveries: a car with an entry in live_liveries/index.json not dressed yet)
	if _livery_mtime != 0:
		for c in _car_names:
			var ln_ := String(_car_names[c]["name"]).to_lower()
			var le_ = _livery_names.get(ln_ + "_c" + str(int(_car_names[c]["color"])), _livery_names.get(ln_))
			if le_ is Dictionary and bool(le_.get("player", false)) and int(c) != int(_merge_player):
				continue  # (the player's own paint, not this car's: _poll_liveries)
			if _library_cars.has(c) and not _livery_applied.has(c) and (_livery_names.has(ln_ + "_c" + str(int(_car_names[c]["color"]))) or _livery_names.has(ln_)):
				return true
	return false


# Library cars loaded on worker threads (2026-11-27): the glTF parse, its textures and the scene's nodes (~0.5-1.3 s a
# car on Motegi, all on the main thread before: the viewer's start stuttered for seconds); the main thread then does
# the rest (_attach_library_car with the loaded scene). FM3_LIB_THREAD=0: as before.
var _lib_tasks := {}  # car -> WorkerThreadPool task id
var _lib_done := {}  # car -> [scene Node, GLTFState] (set by the worker)
var _lib_mutex := Mutex.new()


# (2026-12-08) The car's base-texture PNGs decoded (with mipmaps) on the library worker too, for _load_tex: decoded
# on the main thread at the attach they made most of the attach's ~70-150 ms "meshes" step, a hitch per car.
var _img_pre := {}  # path -> Image (under _lib_mutex)


func _lib_pre_images(path: String, info: Dictionary) -> void:
	var base := path.get_basename()
	var key := str(int(info.get("color", 0)))
	var bt = JSON.parse_string(FileAccess.get_file_as_string(base + "_basetex.json")) if FileAccess.file_exists(base + "_basetex.json") else {}
	var stem := String(bt.get(key, "")) if bt is Dictionary else ""
	var tdir := path.get_base_dir().path_join(String(info.get("name", "")).to_lower() + "_tex/")
	var want := [tdir + (stem + "_lod0.png" if stem != "" else "nodamage_lod0.png")]
	if stem != "":
		want.append_array([tdir + "paint_over_white_" + stem + ".png", tdir + stem + ".png"])
	for p in want:
		_lib_mutex.lock()
		var have_ := _img_pre.has(p)  # (not _tex_cache: the main thread's; _load_tex drops a decode it no longer needs)
		_lib_mutex.unlock()
		if have_ or not FileAccess.file_exists(p):
			continue
		var img := Image.load_from_file(p)
		if img == null:
			continue
		img.generate_mipmaps()
		_lib_mutex.lock()
		_img_pre[p] = img
		_lib_mutex.unlock()


func _lib_load(car, path: String, info: Dictionary = {}) -> void:
	if _ev("FM3_LIB_PRE_TEX") != "0":
		_lib_pre_images(path, info)
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	st.handle_binary_image = 0
	var scene_: Node = null
	if doc.append_from_file(path, st) == OK:
		_bind_textures(st, path, false)
		scene_ = doc.generate_scene(st)
	_lib_mutex.lock()
	_lib_done[car] = [scene_, st]
	_lib_mutex.unlock()


# (2026-12-09) A library car's set-up spread over frames (live only; FM3_LIB_SLICE=0: in one frame as before): its
# meshes' loop yields every LIB_SLICE_US of work, the car hidden until it is complete, one car at a time. At the race
# start each car held one frame for 100-260 ms (materials ~40, glass ~12, the merge ~25, ...).
var _lib_attaching := false
var _lib_settle := false  # (a car just completed: one frame for the parts list and merges before the next car starts)
const LIB_SLICE_US := 6000


func _library_step() -> void:
	# finished loads: attached on this thread (one a frame)
	if _lib_attaching:
		return  # (a car's set-up still spread over frames)
	if _lib_settle:
		# (2026-12-09: the car finished last frame gets its parts list and body merge rebuilt this frame, with
		# _lib_attaching false; starting the next car first kept them waiting until every car was done: a finished car's
		# parts stood where they were attached, its driver unplaced)
		_lib_settle = false
		return
	var ready_ = null
	_lib_mutex.lock()
	for c in _lib_done:
		ready_ = c
		break
	var res: Array = _lib_done.get(ready_, []) if ready_ != null else []
	if ready_ != null:
		_lib_done.erase(ready_)
	_lib_mutex.unlock()
	if ready_ != null:
		WorkerThreadPool.wait_for_task_completion(int(_lib_tasks[ready_]))
		_lib_tasks.erase(ready_)
		_attach_library_car(ready_, res[0])
	# new loads: up to two at a time
	while not _library_queue.is_empty() and _lib_tasks.size() < 2:
		# (2026-12-13: the player's car before the others: last in the stream's order, its cockpit came seconds after the race's
		# first picture; then the nearest. Known from the first drawn frame: waited for, 30 frames at most)
		if _drawn_car_pos.is_empty() and _lib_order_wait < 30:
			_lib_order_wait += 1
			return
		var at_ := 0
		var near_ := INF
		if _cam != null:
			for i_ in _library_queue.size():
				var d_: float = (_drawn_car_pos.get(_library_queue[i_], Vector3.INF) as Vector3).distance_to(_cam.global_position)
				if d_ < near_:
					near_ = d_
					at_ = i_
		var car = _library_queue.pop_at(at_)
		var info: Dictionary = _car_names.get(car, {})
		var path := _gltf_path.get_base_dir().path_join("../cars/%s.gltf" % String(info.get("name", "")).to_lower()).simplify_path()
		_lib_queued_n += 1
		if _ev("FM3_LIB_SKIP_NTH") != "" and _lib_queued_n == int(_ev("FM3_LIB_SKIP_NTH")):
			# (test, 2026-12-06: the n-th car as if it had no library model, as the DLC Volvo 242 in some races: those
			# boots ran the car-parts step at 1.1-1.3 ms a frame instead of 0.13)
			print("world_view: test: car %08X (%s) treated as having no library model" % [car, info.get("name", "")])
			_library_tried[car] = true
			continue
		if info.is_empty() or not FileAccess.file_exists(path):
			_attach_library_car(car)  # (it reports why not)
			continue
		_lib_tasks[car] = WorkerThreadPool.add_task(_lib_load.bind(car, path, info.duplicate()), false, "library car")


# (2026-12-16, a test of imported models in the live race) FM3_CAR_SWAP=<the game's car name>=<a model in out/imports/cars or out/cars>[,...] (lowercase,
# e.g. acu_rsxtypes_02=fm2_acu_42_nsx_02, the FM2 import, FM2-IMPORT.md): the library car's body (its carbin_ parts) replaced by that
# model's meshes, in the same car space (metres, x right, y up, the FM3 axes); the library car's wheels, brakes and cockpit stay, as do
# the stream's matrices. The model's own materials are used as they come (none of the game's car shaders by name).
func _swap_body(scene_: Node, lname: String) -> void:
	if _ev("FM3_CAR_SWAP") == "":
		return
	var to_ := ""
	for pair_ in _ev("FM3_CAR_SWAP").split(",", false):
		if pair_.get_slice("=", 0).strip_edges().to_lower() == lname:
			to_ = pair_.get_slice("=", 1).strip_edges()
	if to_ == "":
		return
	# (2026-12-16) other games' cars live apart from FM3's library, in out/imports/cars (the imports stay optional)
	var p_ := _gltf_path.get_base_dir().path_join("../imports/cars/%s.gltf" % to_).simplify_path()
	if not FileAccess.file_exists(p_):
		p_ = _gltf_path.get_base_dir().path_join("../cars/%s.gltf" % to_).simplify_path()
	var doc_ := GLTFDocument.new()
	var st_ := GLTFState.new()
	if not FileAccess.file_exists(p_) or doc_.append_from_file(p_, st_) != OK:
		print("world_view: car swap: %s did not load" % p_)
		return
	var other_ := doc_.generate_scene(st_)
	var gone_ := 0
	for mi_ in scene_.find_children("carbin_*", "MeshInstance3D", true, false):
		mi_.get_parent().remove_child(mi_)
		mi_.free()
		gone_ += 1
	var added_ := 0
	for mi_ in other_.find_children("*", "MeshInstance3D", true, false):
		var xf_ := Transform3D()
		var n_: Node = mi_
		while n_ != null and n_ != other_:
			if n_ is Node3D:
				xf_ = (n_ as Node3D).transform * xf_
			n_ = n_.get_parent()
		mi_.get_parent().remove_child(mi_)
		mi_.name = "carbin_swap_" + String(mi_.name)
		scene_.add_child(mi_)
		(mi_ as Node3D).transform = xf_
		added_ += 1
	other_.free()
	print("world_view: car swap: %s's body (%d parts) replaced by %s (%d meshes)" % [lname, gone_, to_, added_])


func _attach_library_car(car, loaded: Node = null) -> void:
	_library_tried[car] = true
	var info: Dictionary = _car_names[car]
	var lname := String(info["name"]).to_lower()
	var path := _gltf_path.get_base_dir().path_join("../cars/%s.gltf" % lname).simplify_path()
	if not FileAccess.file_exists(path) or not _cars.has(car) or not _wheels.has(car):
		print("world_view: live car %08X is %s: no library model (%s) or no matrices yet" % [car, info["name"], path])
		if loaded != null:
			loaded.free()
		return
	# (textures with mipmaps but not compressed: compressing a car's 2048 px textures stalled the live view for seconds
	# a car; Godot's own glTF texture loading gives none, and a far car's paint then sampled black)
	var t0 := Time.get_ticks_msec()
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	st.handle_binary_image = 0
	var tt_ := [Time.get_ticks_usec()]
	var scene_: Node = loaded
	if scene_ == null:
		if doc.append_from_file(path, st) != OK:
			print("world_view: live car %08X is %s: its library model %s did not load" % [car, info["name"], path])
			return
		tt_.append(Time.get_ticks_usec())
		_bind_textures(st, path, false)
		tt_.append(Time.get_ticks_usec())
		scene_ = doc.generate_scene(st)
	else:
		tt_.append(Time.get_ticks_usec())
		tt_.append(Time.get_ticks_usec())
	_swap_body(scene_, lname)
	var slice_ := _ev("FM3_LIB_SLICE") != "0" and _live_packets > 0
	if slice_:
		(scene_ as Node3D).visible = false  # (shown once its meshes are set up and placed)
		_lib_attaching = true
	root.add_child(scene_)
	tt_.append(Time.get_ticks_usec())
	var base := path.get_basename()
	_lamp_settings("", path)  # (loads <car>_lamps.json for _lamp_glow)
	var cm = JSON.parse_string(FileAccess.get_file_as_string(base + "_carmaterials.json")) if FileAccess.file_exists(base + "_carmaterials.json") else {}
	var nd = JSON.parse_string(FileAccess.get_file_as_string(base + "_needles.json")) if FileAccess.file_exists(base + "_needles.json") else {}
	var cols = JSON.parse_string(FileAccess.get_file_as_string(base + "_colors.json")) if FileAccess.file_exists(base + "_colors.json") else {}
	var a_att := car_transform(_cars[car], _live_axes)
	_car_inv[car] = a_att.affine_inverse()
	var w_att: Array = _wheels[car]
	var wi := []
	for k in 4:
		wi.append((w_att[k] as Transform3D).affine_inverse())
	_wheel_inv[car] = wi
	var flip := a_att.basis.determinant() < 0.0
	var paint_col := Color(1, 1, 1)
	var metal := 0.0
	var key := str(int(info["color"]))
	if cols is Dictionary and cols.has(key):
		var c: Array = cols[key]
		var scale := 0.6 if bool(info["metallic"]) else 0.8  # (ShaderSettings PaintScale: Metallic.xml 0.6, Normal.xml 0.8)
		paint_col = Color(float(c[0]) * scale, float(c[1]) * scale, float(c[2]) * scale)
		metal = 1.0 if int(c[3]) == 1 else 0.0
	# this colour's own base texture (Combo_Colors BaseTexture, e.g. nodamageblue: the decals in the colour's accent;
	# tools/fm3_car_basetex.py <car>_basetex.json): swapped into the paint and the nodamage materials
	var bt = JSON.parse_string(FileAccess.get_file_as_string(base + "_basetex.json")) if FileAccess.file_exists(base + "_basetex.json") else {}
	var stem := String(bt.get(key, "")) if bt is Dictionary else ""
	var tdir := lname + "_tex/"
	if stem != "":
		print("world_view: live car %08X (%s colour %s) uses base texture %s" % [car, info["name"], key, stem])
	tt_.append(Time.get_ticks_usec())
	if slice_:
		await process_frame  # (the merge below takes ~25-50 ms: a frame of its own)
		if not is_instance_valid(scene_):
			_lib_attaching = false
			return
	_merge_car_body(scene_, car)
	tt_.append(Time.get_ticks_usec())
	if slice_:
		await process_frame
		if not is_instance_valid(scene_):
			_lib_attaching = false
			return
	if nd is Dictionary:
		_attach_driver(scene_, base, nd)
	tt_.append(Time.get_ticks_usec())
	var _mt_ := [0, 0]  # (FM3_ATTACH_TIMING: the meshes step's materials / register, usec)
	var proxy_on := _ev("FM3_CAR_SHADOW_PROXY") == "1" and not _drop_shadows()
	var proxy := [PackedVector3Array(), PackedInt32Array()]
	var n := 0
	var slice_t0_ := Time.get_ticks_usec()
	var yields_ := 0
	for mi in scene_.find_children("*", "MeshInstance3D", true, false):
		if slice_ and Time.get_ticks_usec() - slice_t0_ > LIB_SLICE_US:
			await process_frame
			yields_ += 1
			slice_t0_ = Time.get_ticks_usec()
			if not is_instance_valid(mi):
				continue
		var m := mi as MeshInstance3D
		var nm := String(m.name)
		if stem != "" and m.mesh != null:
			for s_ in m.mesh.get_surface_count():
				var bm := m.mesh.surface_get_material(s_) as BaseMaterial3D
				if bm == null:
					continue
				var mn := String(bm.resource_name)
				var tex_: Texture2D = null
				if mn == "paint":
					tex_ = _load_tex(path, tdir + "paint_over_white_" + stem + ".png")
					if tex_ != null:
						bm.roughness_texture = tex_
				elif mn.ends_with("_nodamage_lod0"):
					tex_ = _load_tex(path, tdir + stem + "_lod0.png")
				elif mn.ends_with("_nodamage"):
					tex_ = _load_tex(path, tdir + stem + ".png")
				if tex_ != null:
					bm.albedo_texture = tex_
		var tm0_ := Time.get_ticks_usec()
		_setup_library_mesh(m, cm if cm is Dictionary else {}, paint_col, metal)
		var tm1_ := Time.get_ticks_usec()
		_mt_[0] += tm1_ - tm0_
		# The paint's base layer by its alpha, as the game's paint draw does (2026-11-30): mix(colour, t.rgb, t.a) on
		# the raw nodamage_lod0 (RGBA). The library's paint texture is that layer composited over white and multiplied
		# by the colour, which painted the Mini Cooper S's light-grey roof panel (alpha 1) in the body colour: black on
		# the Nordschleife where the game's is white. FM3_PAINT_MIX=0: as before.
		if _ev("FM3_PAINT_MIX") != "0" and m.mesh != null:
			var raw_ := _load_tex(path, tdir + (stem + "_lod0.png" if stem != "" else "nodamage_lod0.png"))
			if raw_ != null:
				for s_ in m.get_surface_override_material_count():
					var sm_ := m.get_surface_override_material(s_) as ShaderMaterial
					if sm_ != null and sm_.shader == CARPAINT_SHADER:
						sm_.set_shader_parameter("albedo_tex", raw_)
						sm_.set_shader_parameter("livery", true)
		var wk := -1
		# (any case: the library names its meshes after the car folder, MIT_EclipseGTS_03 on the first PC; lowercase only,
		# every wheel took the body's matrix and sat hidden inside the car, 2026-11-30)
		var mk := RegEx.create_from_string("^(wheel|brake)_[A-Za-z0-9_]+?_([0-3])_").search(nm)
		if mk != null:
			wk = int(mk.get_string(2))
		var needle = null
		if nd is Dictionary and nd.has(nm):
			# the turn in the attach frame (car space -> a_att), its axis flipped if that frame is mirrored
			needle = (nd[nm] as Dictionary).duplicate()
			var pv: Array = needle["pivot"]
			var ax: Array = needle["axis"]
			var p2 := a_att * Vector3(pv[0], pv[1], pv[2])
			var a2 := (a_att.basis * Vector3(ax[0], ax[1], ax[2])).normalized() * (-1.0 if flip else 1.0)
			needle["pivot"] = [p2.x, p2.y, p2.z]
			needle["axis"] = [a2.x, a2.y, a2.z]
		if nm.begins_with("cockpit_"):
			m.visible = false
		# (the library's vertices are in raw car / wheel space: placed by the streamed matrix itself, mirrored or not)
		var off: Transform3D = (w_att[wk] as Transform3D) if wk >= 0 else a_att
		if wk >= 0 and nm.contains("_caliper_"):
			# a caliper does not spin: the wheel's place and axle with the car's up (as fm3_track_export.py's
			# build_wheels), moved with the body; the axle keeps the wheel matrix's handedness (mirrored or not)
			var w := w_att[wk] as Transform3D
			var ax := w.basis.x
			var up := a_att.basis.y.normalized()
			var yv := (up - ax.normalized() * up.dot(ax.normalized())).normalized() * w.basis.y.length()
			var zv := ax.cross(yv).normalized() * w.basis.z.length() * signf(w.basis.determinant())
			off = Transform3D(Basis(ax, yv, zv), w.origin)
			wk = -1
		if nm.begins_with("wheel_") or nm.begins_with("brake_"):
			# (wheels and brakes carry the glTF mirror in their vertices, fm3_car_library.py fz: the wheel matrices are
			# mirrored where the body's is not, so matrix x F is the proper rotation)
			off = off * Transform3D(Basis.from_scale(Vector3(1, 1, -1)), Vector3.ZERO)
		if _drop_shadows():
			m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if proxy_on and wk < 0 and nm.begins_with("carbin_") and m.mesh != null and m.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF 				and not nm.to_lower().contains("_window") and not nm.to_lower().contains("glass") and _proxy_take(proxy, m.mesh):
			m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF  # (its shadow is in the car's proxy)
		if nm.begins_with("carbin_") and m.mesh != null:
			_car_top[car] = maxf(float(_car_top.get(car, -INF)), m.mesh.get_aabb().end.y)  # (the name tag's height)
		if (nm.begins_with("wheel_") or nm.begins_with("brake_")) and _wheel_shadow_minor(nm) \
				and m.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			_wheel_minor_parts.append(m)
			if _wheel_shadow_mode == 1:
				m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var tm2_ := Time.get_ticks_usec()
		_register_part(m, car, off, wk, needle)
		m.global_transform = off  # (now: offline renders; live moves it)
		_mt_[1] += Time.get_ticks_usec() - tm2_
		n += 1
	if proxy_on and not (proxy[1] as PackedInt32Array).is_empty():
		# one shadow caster for the whole body (RENDERER-OPTIMIZATION.md 3): every opaque body part drawn once per
		# shadow cascade instead of each on its own
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = proxy[0]
		arr[Mesh.ARRAY_INDEX] = proxy[1]
		var pm := ArrayMesh.new()
		pm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		var pmi := MeshInstance3D.new()
		pmi.name = "carshadow_proxy"
		pmi.mesh = pm
		pmi.layers = 2
		pmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		scene_.add_child(pmi)
		_register_part(pmi, car, a_att, -1, null)
		pmi.global_transform = a_att
		print("world_view: car %08X shadow proxy: %d triangles" % [car, (proxy[1] as PackedInt32Array).size() / 3])
	if _drop_shadows():
		_add_drop_shadow(scene_, car, a_att, w_att)
	elif _sun_layers_on and _ev("FM3_MIRROR_SHADOWS") != "0":
		# (2026-12-14: the game draws its soft quad under every car beside the sun's shadow: all that is left of it in a tunnel, and what keeps
		# the cars in the mirrors and the cube, whose sun casts no shadows (_sun_layers), from floating. FM3_MIRROR_SHADOWS=2: in those only)
		_add_drop_shadow(scene_, car, a_att, w_att, SUN_AUX_LAYER if _ev("FM3_MIRROR_SHADOWS") == "2" else (1 | SUN_AUX_LAYER))
	_dmg_pending[car] = [scene_, base + "_damage.bin"]  # (loaded once the car is damaged: ~0.27 s a car, _damage_ensure)
	_damage_prefetch(car, base + "_damage.bin")
	_car_scene[car] = scene_
	if _ev("FM3_SCUFF_TEST") != "":
		# (tests: the damage texture on every paint surface at one amount, to look at the scuffs without a crash)
		_damage_ensure(car)
		for p_ in _dmg_parts.get(car, []):
			for si in (p_[0] as MeshInstance3D).get_surface_override_material_count():
				var sm_ := (p_[0] as MeshInstance3D).get_surface_override_material(si) as ShaderMaterial
				if sm_ != null and sm_.shader == CARPAINT_SHADER:
					sm_.set_shader_parameter("force_amt", float(_ev("FM3_SCUFF_TEST")))
	if FileAccess.file_exists(base + "_fm4.json") and _ev("FM3_FM4_MATS") != "0":
		# (2026-12-18) a car built from FM4's own files (tools/fm4_car.py --name <FM3N> --out out/cars, e.g. an EVO port):
		# its parts take FM4's materials (fm4_material.gd; the paint, glass, lamps, gauges and tyres stay the viewer's)
		print("world_view: car %08X %s: FM4 materials on %d parts" % [car, String(info["name"]), FM4MAT.apply_car(scene_, String(info["name"]), false, paint_col)])
	_apply_booth(car, scene_, String(info["name"]))
	_live_player = -2  # (re-evaluate has_live: this car's new paint / glass materials may be the player's)
	_library_cars[car] = true
	if slice_:
		(scene_ as Node3D).visible = true
		_lib_attaching = false
		_lib_settle = true
	print("world_view: live car %08X is %s colour %s: %d meshes from the car library (%d ms%s; paint %s)" % [car, info["name"], key, n, Time.get_ticks_msec() - t0,
		", over %d frames" % (yields_ + 1) if slice_ else "", paint_col])
	if _ev("FM3_ATTACH_TIMING") == "1":
		tt_.append(Time.get_ticks_usec())
		var ds := []
		for k in range(1, tt_.size()):
			ds.append("%d" % ((int(tt_[k]) - int(tt_[k - 1])) / 1000))
		print("world_view: car %08X attach ms: load %s, textures %s, scene %s, set-up %s, merge %s, driver %s, meshes %s (of it: materials %d (paint %d, glass %d, lamp / solid %d, reflector %d), register %d)" % ([car] + ds + [_mt_[0] / 1000, _smt[0] / 1000, _smt[1] / 1000, _smt[2] / 1000, _smt[3] / 1000, _mt_[1] / 1000]))
		_smt = [0, 0, 0, 0]


# The paint booth's parts (BOOTH.md, 2026-12-18): user://booth/<car>.json, written by godot/booth, paints any part of the
# car (bumpers, mirrors, chrome, badges, the cockpit; FM3 paints only the body). A painted part takes a copy of the car's
# own paint material (fm3_carpaint: lit as the body is) in the booth's colour without its texture; matte lowers the
# reflection and highlight, metallic / chrome raise them; glass keeps its material (tinted). The vinyls are not drawn
# here yet (the booth's decals would have to follow the body part; BOOTH.md "Open"). FM3_BOOTH=0: off.
func _booth_parts(media: String) -> Dictionary:
	if media == "" or _ev("FM3_BOOTH") == "0":
		return {}
	var p := "user://booth/%s.json" % media
	if not FileAccess.file_exists(p):
		return {}
	var j = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(j) != TYPE_DICTIONARY:
		return {}
	var out: Dictionary = (j.get("parts", {}) as Dictionary).duplicate()
	# (the parts a baked vinyl layer lies over stay apart too: the layer finds them by name, _apply_booth)
	for L in j.get("vinyl_layers", []):
		for n in L.get("meshes", []):
			if not out.has(n):
				out[n] = {}
	return out


func _apply_booth(car, scene_: Node, media: String) -> void:
	if _ev("FM3_BOOTH") == "0":
		return
	var p := "user://booth/%s.json" % media
	if not FileAccess.file_exists(p):
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(j) != TYPE_DICTIONARY or ((j.get("parts", {}) as Dictionary).is_empty() and (j.get("vinyls", []) as Array).is_empty()):
		return
	var parts: Dictionary = j.get("parts", {})
	if (j.get("vinyl_layers", []) as Array).is_empty():
		_booth_vinyls(car, scene_, j.get("vinyls", []), media)  # (an older file: the vinyls as decals)
	else:
		_booth_vinyl_layers(scene_, j["vinyl_layers"], media)
	var meshes := []
	var stack: Array = [scene_]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		for c in n.get_children():
			stack.append(c)
			if c is MeshInstance3D:
				meshes.append(c)
	var template: ShaderMaterial = null
	for mi in meshes:
		for si in (mi as MeshInstance3D).get_surface_override_material_count():
			var sm := (mi as MeshInstance3D).get_surface_override_material(si) as ShaderMaterial
			if sm != null and sm.shader == CARPAINT_SHADER:
				template = sm
				break
		if template != null:
			break
	var done := 0
	for mi in meshes:
		var m3 := mi as MeshInstance3D
		if not parts.has(String(m3.name)):
			continue
		var e: Dictionary = parts[String(m3.name)]
		var c: Array = e["color"]
		var col := Color(float(c[0]), float(c[1]), float(c[2]))
		var fin := String(e.get("finish", "gloss"))
		if fin.begins_with("fm4:"):
			# an FM4 material from the booth (fm4_material.gd), tinted with the booth colour when it says so
			var bits := fin.split(":")
			var fm := FM4MAT.make(bits[1], FM4MAT.base_of(m3), FM4MAT.cut_of(m3), Color(-1, -1, -1), true, FM4MAT.weave_tile_k(m3) if bits[1].contains("carbon") else 1.0)
			if fm:
				if bits.size() > 2 and bits[2] == "tint":
					fm.set_shader_parameter("use_tint", true)
					fm.set_shader_parameter("tint", Vector3(col.r, col.g, col.b))
				fm.set_meta("booth", true)
				for si in m3.get_surface_override_material_count():
					m3.set_surface_override_material(si, fm)
				done += 1
				continue
		for si in m3.get_surface_override_material_count():
			var cur := m3.get_surface_override_material(si)
			if cur is BaseMaterial3D and (cur as BaseMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_ALPHA:
				var g := (cur as BaseMaterial3D).duplicate() as BaseMaterial3D
				g.albedo_color = Color(col.r, col.g, col.b, g.albedo_color.a)
				m3.set_surface_override_material(si, g)
				continue
			if template == null:
				var sm2 := StandardMaterial3D.new()
				sm2.albedo_color = col
				sm2.metallic = 1.0 if fin in ["metallic", "chrome"] else 0.0
				sm2.roughness = 0.05 if fin == "chrome" else (0.85 if fin == "matte" else 0.2)
				m3.set_surface_override_material(si, sm2)
				continue
			var pm := template.duplicate() as ShaderMaterial
			pm.set_meta("booth", true)
			pm.set_shader_parameter("albedo_tex", null)
			pm.set_shader_parameter("albedo_color", col)
			pm.set_shader_parameter("livery", false)
			pm.set_shader_parameter("metallic", 1.0 if fin in ["metallic", "chrome"] else 0.0)
			# (updated each frame as the body's paint: the cube, the shade, the sun)
			if _car_mats.has(template):
				_car_mats.append(pm)
				if _car_shader_mats.has(car) and (_car_shader_mats[car] as Array).has(template):
					_car_shader_mats[car].append(pm)
			if fin == "matte":
				pm.set_shader_parameter("refl_gain", 0.1)
				pm.set_shader_parameter("spec_gain", 0.15)
			elif fin == "chrome":
				pm.set_shader_parameter("refl_gain", 2.0)
				pm.set_shader_parameter("refl_f0", 0.6)
			m3.set_surface_override_material(si, pm)
		done += 1
	print("world_view: car %08X (%s): %d parts from the paint booth" % [car, media, done])
	if _ev("FM3_BOOTH_DEBUG") == "1":
		create_timer(3.0).timeout.connect(func():
			for mi in meshes:
				var m3 := mi as MeshInstance3D
				if is_instance_valid(m3) and parts.has(String(m3.name)):
					var mm = m3.get_surface_override_material(0)
					print("booth debug: %s visible %s override %s mat_override %s colour %s" % [m3.name, m3.is_visible_in_tree(),
						mm, m3.material_override, mm.get_shader_parameter("albedo_color") if mm is ShaderMaterial else (mm.albedo_color if mm is BaseMaterial3D else null)]))


# The booth's vinyls baked into the parts' own textures (BOOTH.md, vinyl_bake.gd): each layer (user://booth/<png>) lies
# over its parts as their material_overlay, so a vinyl marks only the parts it was put on (no other car, no road).
func _booth_vinyl_layers(scene_: Node, layers: Array, media: String) -> void:
	var by_name := {}
	for mi in scene_.find_children("*", "MeshInstance3D", true, false):
		by_name[String(mi.name)] = mi
	var n_parts := 0
	for L in layers:
		var img := Image.load_from_file(ProjectSettings.globalize_path("user://booth").path_join(String(L["png"])))
		if img == null:
			continue
		img.generate_mipmaps()
		var m := VINYL_BAKE.layer_material(img)
		for n in L.get("meshes", []):
			if by_name.has(n):
				(by_name[n] as MeshInstance3D).material_overlay = m
				n_parts += 1
	print("world_view: %s: %d baked vinyl layers on %d parts" % [media, layers.size(), n_parts])


# The booth's vinyls on a raced car: decals in car space (as the booth saved them: its car root = the library model's
# raw car space) under one anchor that moves as the body's parts do (registered as a body part at the car's attach
# matrix: global = the car's move x attach x the decal's car-space place). Each projects 0.12 m deep along the surface
# normal the booth picked, so it lies on that panel only (the booth's own Decal set-up).
func _booth_vinyls(car, scene_: Node, vin: Array, media: String) -> void:
	if vin.is_empty() or not _car_inv.has(car):
		return
	var dir_ := ProjectSettings.globalize_path("res://").path_join("../out/booth/vinyls").simplify_path()
	var anchor := MeshInstance3D.new()
	anchor.name = "booth_vinyls"
	anchor.mesh = ArrayMesh.new()
	scene_.add_child(anchor)
	var a_att: Transform3D = (_car_inv[car] as Transform3D).affine_inverse()
	_register_part(anchor, car, a_att, -1, null)
	anchor.global_transform = a_att
	var n_ok := 0
	for v in vin:
		var img := Image.load_from_file(dir_.path_join(String(v["vinyl"]) + ".png"))
		if img == null:
			continue
		img.generate_mipmaps()
		var d := Decal.new()
		d.texture_albedo = ImageTexture.create_from_image(img)
		var c: Array = v.get("color", [1, 1, 1, 1])
		d.modulate = Color(float(c[0]), float(c[1]), float(c[2]), float(c[3]) if c.size() > 3 else 1.0)
		var sz := float(v["size"])
		d.size = Vector3(sz, 0.12, sz)
		d.upper_fade = 0.0
		d.lower_fade = 0.0
		var p_: Array = v["pos"]
		var nn: Array = v["normal"]
		var n := Vector3(float(nn[0]), float(nn[1]), float(nn[2])).normalized()
		var ref := Vector3.UP if absf(n.dot(Vector3.UP)) < 0.95 else Vector3.FORWARD
		var x := ref.cross(n).normalized()
		var z := x.cross(n).normalized()
		d.transform = Transform3D(Basis(x, n, z) * Basis(Vector3.UP, deg_to_rad(float(v["rot"]))),
				Vector3(float(p_[0]), float(p_[1]), float(p_[2])))
		anchor.add_child(d)
		n_ok += 1
	print("world_view: car %08X (%s): %d vinyls from the paint booth" % [car, media, n_ok])


# Debug (offline, the grid scene): --library-swap <car>:<colour>:<metallic 0|1> hides the scene's (captured) copy of a
# car and puts its library model in the same place (its matrices from work/fir/grid-cars.json), so a render compares
# the library car with the captured one in the same light.
func _library_swap_test(spec: String) -> void:
	var parts := spec.split(":")
	var lname := parts[0].to_lower()
	var centre := Vector3.ZERO
	var cnt := 0
	for mi in _scene.find_children("*", "MeshInstance3D", true, false):
		var nm := String(mi.name).to_lower()
		if nm.contains("_" + lname + "_") or nm.begins_with("carbin_" + lname) or nm.begins_with("wheel_" + lname) or nm.begins_with("brake_" + lname) or nm.begins_with("cockpit_" + lname):
			if nm.begins_with("carbin_"):
				centre += (mi as MeshInstance3D).transform * (mi as MeshInstance3D).get_aabb().get_center()  # (glTF nodes at the root)
				cnt += 1
			(mi as MeshInstance3D).visible = false
	if cnt == 0:
		print("world_view: --library-swap: no %s in the scene" % lname)
		return
	centre /= cnt
	var gc = JSON.parse_string(FileAccess.get_file_as_string(_gltf_path.get_base_dir().path_join("../../../work/fir/grid-cars.json").simplify_path()))
	var best = null
	var bd := INF
	for c in gc["cars"]:
		var mtx: Array = c["matrix"]
		var o := Vector3(mtx[12], mtx[13], -float(mtx[14]))
		if o.distance_to(centre) < bd:
			bd = o.distance_to(centre)
			best = c
	var pkt := PackedByteArray()
	pkt.resize(96)
	for i in 16:
		pkt.encode_float(16 + 4 * i, float(best["matrix"][i]))
	var wpk := PackedByteArray()
	wpk.resize(280)
	for k in 4:
		for i in 16:
			wpk.encode_float(16 + 64 * k + 4 * i, float(best["wheels"][k][i]))
	var ws := []
	for k in 4:
		ws.append(wheel_transform(wpk, k, _live_axes))
	_cars[-7] = pkt
	_wheels[-7] = ws
	_car_names[-7] = {"name": parts[0], "color": int(parts[1]), "metallic": parts[2] == "1"}
	_attach_library_car(-7)
	# (car:colour:metallic:hide1,hide2,..: library meshes whose names contain these stay hidden; 'noshadow' = the
	# library car casts no shadow)
	if parts.size() > 3:
		for p in _car_parts:
			if p[1] == -7:
				for h in parts[3].split(","):
					if h == "noshadow" and p[0] is GeometryInstance3D:
						(p[0] as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					elif h != "" and String((p[0] as Node).name).contains(h):
						(p[0] as Node3D).visible = false
	print("world_view: --library-swap %s (matrix %.2f m from the captured car)" % [lname, bd])


# A library car mesh's materials, as the scene's cars get them in the loader: paint (the game's colour), glass / lens
# (the game's settings), gauges, plain parts (vertex brightness, chrome and rim levels).
var _merge_skip_re: RegEx = null
var _smt := [0, 0, 0, 0]  # (FM3_ATTACH_TIMING: usec in the paint, glass, lamp + solid materials, the rest)


func _setup_library_mesh(mi: MeshInstance3D, cm: Dictionary, paint_col: Color, metal: float) -> void:
	mi.layers = 2
	var nm := String(mi.name)
	# (optimizing, 2026-11-27: lamps, glass, lenses, gauges, mirrors, badges and reflectors cast no sun shadow: their
	# shadows are hidden in the body's; each shadow-casting mesh is drawn again per cascade. FM3_CAR_SMALL_SHADOWS=1 keeps them)
	if _merge_skip_re == null:
		_merge_skip_re = RegEx.create_from_string(CAR_MERGE_SKIP)  # (2026-12-08: compiled once, was per mesh)
	if nm.begins_with("carbin_") and _ev("FM3_CAR_SMALL_SHADOWS") != "1" and _merge_skip_re.search(nm) != null:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# (tests: FM3_HIDE_PARTS=<name part>,... hides library meshes whose names contain one, to find which part draws what)
	for h in _ev("FM3_HIDE_PARTS").split(",", false):
		if nm.contains(h):
			mi.visible = false
			mi.set_meta("fm3_hidden", true)  # (kept hidden by the in-car switching too)
	for s in mi.mesh.get_surface_count():
		var m0 := mi.mesh.surface_get_material(s) as BaseMaterial3D
		if m0 == null:
			continue
		var m := m0.duplicate() as BaseMaterial3D
		if m.roughness_texture != null and m.albedo_texture != null:
			m.albedo_color = paint_col
			m.metallic = metal
			var ts0_ := Time.get_ticks_usec()
			var pm := _car_material(CARPAINT_SHADER, m, _gltf_path, "FM3_CARPAINT",
				["refl_gain", "refl_f0", "spec_gain", "spec_power", "shadow_strength", "refl_metal"])
			pm.set_shader_parameter("sun_dir", _sun_to)
			pm.set_shader_parameter("cull_back", _ev("FM3_CULL_BACK") == "1")
			if _ev("FM3_HDR_CLAMP") != "":
				pm.set_shader_parameter("hdr_clamp", float(_ev("FM3_HDR_CLAMP")))
			mi.set_surface_override_material(s, pm)
			_smt[0] += Time.get_ticks_usec() - ts0_
			continue
		if _blended(m) and m.roughness < 0.1 and m.albedo_texture == null:
			var ts1_ := Time.get_ticks_usec()
			var lens := nm.contains("detail_glass") or nm.contains("red_glass")
			var gm := _car_material(_lens_shader() if lens else CARGLASS_SHADER, m, _gltf_path, "FM3_CARGLASS",
				["env_scale", "fresnel_min", "fresnel_power", "max_opacity"])
			if lens and gm.shader == CARGLASS_SHADER:
				gm.set_shader_parameter("lens", true)
				gm.set_shader_parameter("lens_filter", _lens_filter())
				gm.set_shader_parameter("lens_light", float(_ev("FM3_LENS_LIGHT")) if _ev("FM3_LENS_LIGHT") != "" else LENS_LIGHT)
				gm.set_shader_parameter("amber_light", float(_ev("FM3_AMBER_LIGHT")) if _ev("FM3_AMBER_LIGHT") != "" else AMBER_LIGHT)
				gm.set_shader_parameter("lens_lift", float(_ev("FM3_LENS_LIFT")) if _ev("FM3_LENS_LIFT") != "" else LENS_LIFT)
				gm.set_shader_parameter("live_lens", _ev("FM3_LIVE_LENS") != "0")  # (CrownJewel lenses 18.93 -> 12.25)
				if _game_lamps():
					gm.set_shader_parameter("game_lens", true)
					gm.set_shader_parameter("lens_debug", _ev("FM3_LENS_DEBUG") == "1")
					var lt_ := _lights_texture(nm)
					gm.set_shader_parameter("has_lens_tex", lt_ != null)
					if lt_ != null:
						gm.set_shader_parameter("lens_tex", lt_)
			if not lens and _lamp_cover(nm) and _ev("FM3_COVER_BLEND") != "0":
				# A lamp's clear outer cover (<glass>) over its lens: both read the screen as it was before the transparent
				# pass (gamma_blend), so whichever drew second replaced the other; the PT Cruiser's covers drew after its
				# red lenses and left grey rings (only the lens edge the cover misses). Covers blend normally and last.
				gm.set_shader_parameter("gamma_blend", false)
				gm.render_priority = 1
			if nm.begins_with("cockpit_") and _ev("FM3_COCKPIT_GLASS_BLEND") != "0":
				# The cockpit's own windows likewise (2026-11-30): through gamma_blend they showed the screen as it was before
				# the transparent pass, so the blended road decals behind the windscreen vanished in-car (Sebring's start
				# chequer and logos; with the windows hidden in-car 22.4 -> 17.7). Normal blending, drawn last.
				gm.set_shader_parameter("gamma_blend", false)
				gm.render_priority = 1
			var gp: Dictionary = cm.get(nm, {})
			for k in gp:
				var v = gp[k]
				if v is Array:
					gm.set_shader_parameter(k, Vector4(v[0], v[1], v[2], v[3]) if k == "glass_color" else Vector3(v[0], v[1], v[2]))
				else:
					gm.set_shader_parameter(k, float(v))
			gm.set_shader_parameter("sun_dir", _sun_to)
			_lens_sync(gm)
			if _ev("FM3_PLAYER_CAR") != "" and nm.contains(_ev("FM3_PLAYER_CAR")):
				gm.set_shader_parameter("player_glass", true)
			mi.set_surface_override_material(s, gm)
			_smt[1] += Time.get_ticks_usec() - ts1_
			continue
		if nm.contains("gauge") and m.albedo_texture != null and not ((nm.contains("gauge_emissive") or (nm.contains("gauge_needle") and _has_transfer(mi.mesh, s))) and nm.begins_with("cockpit_") \
				and (_ev("FM3_GAUGE_LIT") == "1" or COCKPIT_MODE == 6)):
			var gg := ShaderMaterial.new()
			gg.shader = load("res://viewer/fm3_gauge.gdshader")
			gg.set_shader_parameter("tex", m.albedo_texture)
			gg.set_shader_parameter("gain", GAUGE_GAIN)
			mi.set_surface_override_material(s, gg)
			continue
		m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
		var chrome_ := _car_chrome_material(m, nm, mi.mesh, s)
		if chrome_ != null:
			mi.set_surface_override_material(s, chrome_)
			continue
		if nm.contains("_interior_") or nm.contains("_seat"):
			# the exterior model's own cabin, seen through the windows: dark in the game (CABIN_K)
			m.albedo_color = Color(m.albedo_color.r * CABIN_K, m.albedo_color.g * CABIN_K, m.albedo_color.b * CABIN_K, m.albedo_color.a)
			m.metallic_specular = 0.0
		m.cull_mode = BaseMaterial3D.CULL_BACK if _ev("FM3_CULL_BACK") == "1" or nm.begins_with("driver_") else BaseMaterial3D.CULL_DISABLED
		m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		if m.roughness >= 0.9:
			m.metallic_specular = 0.04
		if m.metallic >= 0.9:
			m.albedo_color = Color(m.albedo_color.r * CHROME_SCALE, m.albedo_color.g * CHROME_SCALE, m.albedo_color.b * CHROME_SCALE, m.albedo_color.a)
		elif nm.begins_with("wheel_"):
			m.albedo_color = Color(m.albedo_color.r * RIM_SCALE, m.albedo_color.g * RIM_SCALE, m.albedo_color.b * RIM_SCALE, m.albedo_color.a)
			m.metallic_specular = RIM_SPECULAR
		if mi.mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_COLOR:
			m.vertex_color_use_as_albedo = true
		if m.albedo_texture == null and m.metallic < 0.5 and not _blended(m) and maxf(m.albedo_color.r, maxf(m.albedo_color.g, m.albedo_color.b)) < 0.22:  # (sRGB: the glTF's linear 0.007-0.03)
			# black plastic / rubber / frame parts (flat near-black materials; tests FM3_PLASTIC_SPEC, FM3_PLASTIC_K)
			m.metallic_specular = float(_ev("FM3_PLASTIC_SPEC")) if _ev("FM3_PLASTIC_SPEC") != "" else PLASTIC_SPEC
			var pk_ := float(_ev("FM3_PLASTIC_K")) if _ev("FM3_PLASTIC_K") != "" else 1.0
			m.albedo_color = Color(m.albedo_color.r * pk_, m.albedo_color.g * pk_, m.albedo_color.b * pk_, m.albedo_color.a)
			if _ev("FM3_PLASTIC_ROUGH") != "":
				m.roughness = float(_ev("FM3_PLASTIC_ROUGH"))
		var ts2_ := Time.get_ticks_usec()
		var lamp_ := _lamp_material(m, nm, _gltf_path)
		if lamp_ != null:
			mi.set_surface_override_material(s, lamp_)
			_smt[2] += Time.get_ticks_usec() - ts2_
			continue
		var solid_ := _car_solid_material(m, nm, mi.mesh, s)
		if solid_ != null:
			mi.set_surface_override_material(s, solid_)
			_smt[2] += Time.get_ticks_usec() - ts2_
			continue
		_smt[2] += Time.get_ticks_usec() - ts2_
		var ts3_ := Time.get_ticks_usec()
		_add_reflector_pass(m, nm, _gltf_path)
		mi.set_surface_override_material(s, m)
		_smt[3] += Time.get_ticks_usec() - ts3_


func _attach_cars() -> void:
	_car_attached = true
	var inv := _car_inv
	for car in _cars:
		inv[car] = car_transform(_cars[car], _live_axes).affine_inverse()
		if _wheels.has(car):
			var wi := []
			for w in _wheels[car]:
				wi.append((w as Transform3D).affine_inverse())
			_wheel_inv[car] = wi
	var per_car := {}
	var per_wheel := {}
	for mi in _scene.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		if m.mesh == null:
			continue
		var box: AABB = m.global_transform * m.get_aabb()
		if box.size.x > 6.0 or box.size.y > 6.0 or box.size.z > 6.0:
			continue
		for car in _cars:
			var inside := true
			for k in 8:
				var p: Vector3 = inv[car] * box.get_endpoint(k)
				if absf(p.x) > 1.5 or absf(p.y) > 2.0 or absf(p.z) > 3.2:
					inside = false
					break
			if inside:
				# A wheel's mesh (centre within 0.45 m of a wheel's centre, under 1 m across) follows that wheel's spin and
				# steering; everything else the body. (placed at D * this, D = A(t) * A(0)^-1)
				var wk := -1
				# (brake calipers do not spin: they stay with the body; fm3_track_export.py build_wheels)
				if _wheels.has(car) and maxf(box.size.x, maxf(box.size.y, box.size.z)) < 1.0 and not String(m.name).contains("caliper"):
					var c := box.get_center()
					var best_d := 0.45
					for k in 4:
						var d := c.distance_to((_wheels[car][k] as Transform3D).origin)
						if d < best_d:
							best_d = d
							wk = k
				_register_part(m, car, m.global_transform, wk)
				per_car[car] = per_car.get(car, 0) + 1
				if wk >= 0:
					per_wheel[car] = per_wheel.get(car, 0) + 1
				break
	# A captured car has dozens of meshes; a few matched ones are scene meshes near a grid slot (Motegi: 1 mesh on the
	# Charger, which then never got its library model): those stay static and the car is left to the car library.
	for car in per_car.keys():
		if int(per_car[car]) < 10:
			_car_parts = _car_parts.filter(func(p): return p[1] != car)
			_parts_gen += 1
			_cars_with_parts.erase(car)
			print("world_view: live car %08X: %d stray scene meshes left in place (the car library's model instead)" % [car, per_car[car]])
			per_car[car] = 0
			per_wheel[car] = 0
	for car in _cars:
		var o := car_transform(_cars[car], _live_axes).origin
		print("world_view: live car %08X at (%.2f, %.2f, %.2f): %d meshes attached (%d on its wheels)" % [car, o.x, o.y, o.z,
			per_car.get(car, 0), per_wheel.get(car, 0)])
		if per_car.get(car, 0) == 0 and _car_names.has(car) and not _library_tried.has(car) and not _library_queue.has(car) and not _lib_tasks.has(car):
			_library_queue.append(car)  # (its name came before this first attach)
	if per_car.size() < _cars.size():
		print("world_view: (a car with no meshes: the game was not at the glTF's grid when the viewer started, or its model is missing)")


var _view_xf := Transform3D()  # (the last view set: the game camera live; the PVS looks it up)
var _view_set := false


func _set_view(xf: Transform3D) -> void:
	# (2026-12-05: also with triple screens, where the window's camera draws nothing: the sky dome, the exposure and
	# others follow it; standing at the start, the dome cut through the track beside the moving car: a sky strip and a
	# blurred panorama card in the triple views)
	_cam.global_transform = xf
	_view_xf = xf
	_view_set = true
	if not _screens.is_empty():
		for scr in _screens:
			var c: Camera3D = scr["camera"]
			c.global_transform = TripleCameras.screen_transform(xf, float(scr.get("rot_y", 0.0)))


func _live_step() -> void:
	if Input.is_key_pressed(KEY_ESCAPE):
		quit(0)
		return
	# (2026-12-08) F5: the in-car mirror every frame / 60 times a second; F6: the HUD (gauges, map) likewise. Saved to
	# user://fm3_options.json (mirror_hz, hud_hz). (F8 and F12 are ReGPU's, F10 Windows' menu key.)
	var f5 := Input.is_key_pressed(KEY_F5)
	if f5 and not _f5:
		_opt_toggle_hz("mirror_hz")
	_f5 = f5
	var f6 := Input.is_key_pressed(KEY_F6)
	if f6 and not _f6:
		_opt_toggle_hz("hud_hz")
	_f6 = f6
	# (2026-12-09) F9: the reflection cube by refresh rate / redrawn every 5 m (cube_step)
	var f9 := Input.is_key_pressed(KEY_F9)
	if f9 and not _f9:
		_opt_toggle_hz("cube_step", 5)
	_f9 = f9
	# (2026-12-20) F3: the driving cameras on Godot's car / the game's own camera with its shake
	var f3 := Input.is_key_pressed(KEY_F3)
	if f3 and not _f3:
		_own_cam_on = not _own_cam_on
		print("world_view: driving camera: %s" % ("Godot's" if _own_cam_on else "the game's"))
	_f3 = f3
	var f7 := Input.is_key_pressed(KEY_F7)
	if f7 and not _f7:
		_steer_mode = STEER_MODES[(STEER_MODES.find(_steer_mode) + 1) % STEER_MODES.size()]
		print("world_view: steering wheel: %s" % _steer_mode)
	_f7 = f7
	var tab := Input.is_key_pressed(KEY_TAB)
	if tab and not _live_tab and _live_dirs.size() > 1:
		_live_director = _live_dirs[(_live_dirs.find(_live_director) + 1) % _live_dirs.size()]
		print("world_view: live director %08X%s" % [_live_director, " (the drawn camera)" if _live_director == _live_dirs[0] else ""])
	_live_tab = tab
	# A picture on request: create <out>.shot and the next frame is saved to <out> (the file is removed). Held (up to
	# 10 s) while streamed cars still wait for their library model: on the capture-free CrownJewel the three cars loaded
	# last were missing from live_compare's picture (one load a frame, ~0.4 s each).
	if _out != "" and FileAccess.file_exists(_out + ".shot") and _shot_held_since < 0:
		_shot_held_since = Time.get_ticks_msec()
	if _out != "" and _shot_held_since >= 0 and _cars_pending() and Time.get_ticks_msec() - _shot_held_since < 20000:
		_shot_settle = 3
	elif _out != "" and _shot_settle > 0 and FileAccess.file_exists(_out + ".shot"):
		_shot_settle -= 1  # (a few frames more: what the last load changed, e.g. has_live, is drawn one frame later)
	elif _out != "" and FileAccess.file_exists(_out + ".shot"):
		_shot_held_since = -1
		DirAccess.remove_absolute(_out + ".shot")
		_root_picture().save_png(_out)
		print("world_view: saved ", _out)
		if _ev("FM3_DUMP_LIVE_CUBE") != "":
			# (debug: the live cube's six faces beside the picture, <out>.cube<k>.png, k = +x -x +y -y +z -z in glTF
			# space; for comparing with the game's own car cube)
			for k_ in _live_cube_vps.size():
				(_live_cube_vps[k_] as SubViewport).get_texture().get_image().save_png(_out + ".cube%d.png" % k_)
			print("world_view: live cube faces saved at ", _live_cube_cams[0].global_transform.origin if not _live_cube_cams.is_empty() else "-")
	var latest := PackedByteArray()
	var raw_now := Time.get_ticks_usec() / 1e6
	# The viewer's clock, steadied (2026-11-23): its frames reach the screen at a fixed refresh, but the time this code
	# runs wobbles by a millisecond or so; sampling the game at that raw time put the wobble into the motion. Each frame
	# advances by the smoothed frame interval, pulled 5% toward the raw time; a jump (a hitch) resets it.
	if _live_last_now > 0.0:
		var d := raw_now - _live_last_now
		if d > 0.0005 and d < 0.1:
			_view_dt = lerpf(_view_dt, d, 0.02)
	_live_last_now = raw_now
	var pred := _view_t + _view_dt
	_view_t = raw_now if _view_t == 0.0 or absf(raw_now - pred) > 0.03 else pred + 0.05 * (raw_now - pred)
	var now := _view_t
	_fl_packets = _udp.get_available_packet_count()
	var budget := 4000  # (a frame always ends: after a stall the backlog is caught up over a few frames)
	var tpk_ := Time.get_ticks_usec()
	while _udp.get_available_packet_count() > 0 and budget > 0:
		budget -= 1
		var b := _udp.get_packet()
		var mg_ := b.slice(0, 4).get_string_from_ascii() if b.size() >= 4 else ""  # (the type, read once)
		if b.size() == 212 and mg_ == "FM3B" and b.decode_u32(4) == 1:
			# every car's brake (and throttle) from its own physics object (2026-11-27): the brake lights
			for i in mini(int(b.decode_u32(8)), 16):
				_car_brake[int(b.decode_u32(12 + 12 * i))] = [b.decode_float(16 + 12 * i), Time.get_ticks_msec()]
			continue
		if (b.size() == 596 or b.size() == 600) and mg_ == "FM3B" and b.decode_u32(4) >= 3:
			if b.size() == 600:
				_player_car = int(b.decode_u32(596))  # (v4)
			# v3: + each wheel's loose-surface value (+352 of its block: 1 on the gravel trap) and surface byte
			for i in mini(int(b.decode_u32(8)), 16):
				var o3 := 12 + 36 * i
				var c3 := int(b.decode_u32(o3))
				_car_brake[c3] = [b.decode_float(o3 + 4), Time.get_ticks_msec()]
				_car_steer[c3] = b.decode_float(o3 + 12)
				_car_loose[c3] = PackedFloat32Array([b.decode_float(o3 + 16), b.decode_float(o3 + 20), b.decode_float(o3 + 24), b.decode_float(o3 + 28)])
				_car_surf[c3] = b.slice(o3 + 32, o3 + 36)
			continue
		if b.size() == 276 and mg_ == "FM3B" and b.decode_u32(4) == 2:
			# v2: + each car's own steering (physics +3416): the AI cars' steering wheels and drivers' hands turn by it
			for i in mini(int(b.decode_u32(8)), 16):
				var o_ := 12 + 16 * i
				var c_ := int(b.decode_u32(o_))
				_car_brake[c_] = [b.decode_float(o_ + 4), Time.get_ticks_msec()]
				_car_steer[c_] = b.decode_float(o_ + 12)
			continue
		if b.size() == 2068 and mg_ == "FM3P" and b.decode_u32(4) == 3:
			var tpp_ := Time.get_ticks_usec()
			_parts_packet(b)
			_pf("pk_parts", tpp_)
			continue
		if b.size() == 8080 and mg_ == "FM3D" and b.decode_u32(4) == 1:
			var tpd_ := Time.get_ticks_usec()
			_damage_packet(b)
			_pf("pk_damage", tpd_)
			continue
		if mg_ == "FM3O" and b.size() >= 32 and b.decode_u32(4) == 1 and b.size() == 32 + 104 * int(b.decode_u32(16)):
			# the track's loose objects hit by a car (fm3_props.gd, 2026-12-13)
			if PROPS_MOVE:
				if _props == null:
					_props = PROPS_SCRIPT.new(self)
				# (a frozen game sends no drawn frames: the packet's own time)
				_props.packet(b, float(_live_frames[-1]["t"]) if not _live_frames.is_empty() else b.decode_double(24), _frame_dt, _live_axes)
			continue
		if b.size() == 56 and mg_ == "FM3T":
			var tpt_ := Time.get_ticks_usec()
			_live_track(b.slice(8, 40).get_string_from_ascii(), b.slice(40, 48).get_string_from_ascii())
			_lap_total_for(b.slice(8, 40).get_string_from_ascii(), b.slice(40, 48).get_string_from_ascii())
			_pf("pk_track", tpt_)
			continue
		if (b.size() == 72 or b.size() >= 104) and mg_ == "FM3N":
			# which car (media name, Combo_Colors colour, paint type): cars the glTF lacks come from the car library;
			# v2 (2026-11-30): its driver's name, for the HUD's name tags
			var ncar := int(b.decode_u32(8))
			_car_names[ncar] = {"name": b.slice(20, 64).get_string_from_ascii(), "color": int(b.decode_u32(12)),
				"metallic": b.decode_u32(16) == 1, "driver": b.slice(72, 104).get_string_from_ascii() if b.size() >= 104 else ""}
			if _car_attached and not _cars_with_parts.has(ncar) and not _library_tried.has(ncar) and not _library_queue.has(ncar) and not _lib_tasks.has(ncar):
				_library_queue.append(ncar)  # (loaded after the packets, one a frame: a load takes ~0.3 s)
			continue
		if mg_ == "FM3E" and b.size() >= 32:
			# The player's engine speed (rpm) and redline: only the player's cockpit is shown, so its tach takes this;
			# v2 also player 1's steering input and the racing wheel's lock (the cockpit steering wheel).
			_engine_rpm = b.decode_float(12)
			_engine_redline = b.decode_float(16)
			if b.decode_u32(4) >= 2 and b.size() >= 40:
				_steer = clampf(b.decode_float(20), -1.0, 1.0)
				_steer_lock = float(b.decode_u32(24))
			if b.decode_u32(4) >= 3 and b.size() >= 40:
				_player_brake = clampf(b.decode_float(28), 0.0, 1.0)
			if b.decode_u32(4) >= 4 and b.size() >= 56:
				# v4: the car's own controls and gear from its physics object (throttle, brake, gear, clutch)
				_player_throttle = clampf(b.decode_float(40), 0.0, 1.0)
				# (the brake lights follow the car's own brake, not the pad's: it also brakes by itself, e.g. held on the
				# grid before the start, where the game's tail lights are lit and ours were dark; FM3_PAD_BRAKE_LIGHTS=1: old)
				if _ev("FM3_PAD_BRAKE_LIGHTS") == "":
					_player_brake = clampf(b.decode_float(44), 0.0, 1.0)
				var g_ := int(b.decode_u32(48))
				if g_ != _player_gear and _ev("FM3_ENGINE_LOG") != "":
					print("engine: gear %d -> %d at %.0f rpm, throttle %.2f, car brake %.2f, clutch %.2f, speed %.1f m/s" % [_player_gear, g_,
						_engine_rpm, _player_throttle, b.decode_float(44), b.decode_float(52),
						b.decode_float(56) if b.size() >= 76 else -1.0])
				_player_gear = g_
			if b.decode_u32(4) >= 11 and b.size() >= 156:
				# v11: what the gauges run over
				if b.decode_float(136) > 1.0:
					_gauge_top = b.decode_float(136)
				if b.decode_float(144) > 0.0:
					_gauge_fuel = b.decode_float(140) / b.decode_float(144)
				_gauge_boost = b.decode_float(148)
				_gauge_boost_max = b.decode_float(152)
			if b.decode_u32(4) >= 5 and b.size() >= 76:
				# v5: the car's speed and its four wheels' speeds, m/s
				_player_speed = b.decode_float(56)
				for i in 4:
					_player_wheel_speed[i] = b.decode_float(60 + 4 * i)
			if b.decode_u32(4) >= 9 and b.size() >= 132:
				# v9: the race clock (s), the race position (1-based) and the track segment (laps counted from its drops)
				var clk := b.decode_float(120)
				# (the clock runs through the countdown on the grid and starts again from 0 at the start, while the game's
				# HUD shows 00:00.000 until then: the HUD's race time is held at 0 until the clock resets or the car moves,
				# 2026-11-27; a viewer started mid-race sees the car moving at once)
				# (2026-12-05) On the full route (the pre-race menu, then the race) the clock does not restart: it ran on
				# through the pre-race menu (a stage B race: ours 01:31.4 against the game's HUD 00:08.8). FM3E v10 sends the
				# HUD's own race time (physics +2776, tools/research/racestart.ps1): used when present; v9 keeps the restart.
				if b.decode_u32(4) >= 10 and b.size() >= 136:
					var ht_ := b.decode_float(132)
					if absf(ht_ - _race_hud_time) > 1e-4:
						_race_hud_ms = Time.get_ticks_msec()
					_race_hud_time = ht_
					if _race_hud_time > 0.0:
						_race_started = true
						_race_hud_valid = true
				# (2026-12-05, a driven stage B race: +2776 stayed 0.00 the whole race while the clock restarted at the
				# start; that left the race "not started" and the game's overlay on throughout (the user's video). So the
				# clock's restart counts too. (Not the car moving: it rolls in the intro, before the green)
				# (2026-12-18, Free Play New York with the AI driving the player: after the start the clock restarted again
				# ~23 s in, and the game's race time is the sum of the pieces (23.26 + 1.34 = the HUD's 24.598): once the race
				# has started, a restart adds the piece before it instead of starting the race over)
				var clk_raw := clk
				if _race_clock_raw >= 0.0 and clk_raw + 0.5 < _race_clock_raw:
					if _race_started:
						_race_clock_base += _race_clock_raw
					else:
						_race_clock_base = 0.0
					_race_started = true  # (the clock restarted: the start, as on the grid test)
				_race_clock_raw = clk_raw
				clk = _race_clock_base + clk_raw
				if absf(clk - _race_clock) > 1e-4:
					_race_clock_ms = Time.get_ticks_msec()
				_race_clock = clk
				_race_place = int(b.decode_u32(124))
				var seg := int(b.decode_u32(128))
				if _race_segment >= 0 and seg + 50 < _race_segment and _race_clock > 1.0:
					_race_laps += 1  # (the segment drops back at the start / finish line)
					if _race_laps >= 2:
						# (a whole lap done: the game's "last" and "best"; the first crossing only starts lap 1)
						_race_last_lap = _race_clock - _race_lap_start
						_race_best_lap = _race_last_lap if _race_best_lap < 0.0 else minf(_race_best_lap, _race_last_lap)
					_race_lap_start = _race_clock
				_race_segment = seg
			if b.decode_u32(4) >= 6 and b.size() >= 92:
				# v6: the tyres' temperatures, deg C, FL FR RR RL (the game's telemetry page's values)
				for i in 4:
					_player_tyre_temp[i] = b.decode_float(76 + 4 * i)
			if b.decode_u32(4) >= 7 and b.size() >= 108:
				# v7: the suspension's position, m (the telemetry page's travel = its change from rest)
				for i in 4:
					_player_suspension[i] = b.decode_float(92 + 4 * i)
			if b.decode_u32(4) >= 8 and b.size() >= 120:
				# v8: the car's acceleration in its own frame, m/s2 (x right, y up, z forward: the physics object's own)
				_player_acc = Vector3(b.decode_float(108), b.decode_float(112), b.decode_float(116))
				_player_acc_ok = _player_acc != Vector3.ZERO or _player_acc_ok
			continue
		if b.size() == 280 and mg_ == "FM3W" and b.decode_u32(4) == 1:
			# A car's four wheels as drawn (spin and steering), right after that car's datagram.
			var wcar := int(b.decode_u32(12))
			var ws := []
			for k in 4:
				ws.append(wheel_transform(b, k, _live_axes))
			_wheels[wcar] = ws
			if not _live_frames.is_empty():
				_live_frames[-1]["wheels"][wcar] = ws
			continue
		if b.size() != 96 or (b.decode_u32(4) != 1 and not (mg_ == "FM3K" and b.decode_u32(4) == 2)):
			continue
		var magic := mg_
		if magic == "FM3V":
			# A drawn game frame begins: its camera, then (the datagrams after it) its cars.
			# Its time on a steady timeline (2026-11-23): the game advances a fixed step per frame (the car moves the
			# same distance each frame to 0.2%), but the timestamps, taken on the render thread, wobble +-1.5 ms, and
			# placing frames by them made the shown motion uneven. So frame n sits one smoothed interval per frame
			# number after the last, pulled 2% toward its raw time; a gap of more than 50 ms resets the timeline.
			var raw_t := b.decode_double(88)
			var seq := int(b.decode_u32(8))
			var t := raw_t
			if not _live_frames.is_empty() and seq > _game_seq:
				var n := seq - _game_seq
				var dt := (raw_t - _game_raw) / n
				if dt > 0.0005 and dt < 0.1:
					_frame_dt = lerpf(_frame_dt, dt, 0.02)
				var pred_t := float(_live_frames[-1]["t"]) + _frame_dt * n
				t = raw_t if absf(raw_t - pred_t) > 0.05 else pred_t + 0.02 * (raw_t - pred_t)
			_game_seq = seq
			_game_raw = raw_t
			# Viewer clock minus game clock: a slow average (the old "smallest seen" crept up and snapped back).
			_clock_off = now - t if _clock_off == INF or absf((now - t) - _clock_off) > 0.1 else lerpf(_clock_off, now - t, 0.01)
			if _fl_path != "" and _fl_t0 > 0:
				var fs_ := live_transform(b, _live_axes)
				_fl_steps.append_array(PackedFloat64Array([raw_t, t, raw_now, now, fs_.origin.x, fs_.origin.y, fs_.origin.z, fs_.basis.x.x, fs_.basis.x.y,
					fs_.basis.x.z, fs_.basis.y.x, fs_.basis.y.y, fs_.basis.y.z, fs_.basis.z.x, fs_.basis.z.y, fs_.basis.z.z]))
			_live_frames.append({"t": t, "cam": live_transform(b, _live_axes), "fov": b.decode_float(80), "cars": {}, "wheels": {}})
			_live_vtable = int(b.decode_u32(84))  # (the game's active camera: first-person views show the cockpit)
			if _live_frames.size() > 128:  # (128: ~0.35 s of the game's 360 Hz tick stream, FM3_LIVE_TICK; 32 before)
				_live_frames.pop_front()
			_live_has_drawn = true
			continue
		if magic == "FM3K":
			var car := int(b.decode_u32(12))
			_car_seen[car] = Time.get_ticks_msec()
			# The car's speed (m/s, smoothed) from its positions and the game's timestamps: the wheels' motion blur.
			var pos := Vector3(b.decode_float(64), b.decode_float(68), b.decode_float(72))
			var tk := b.decode_double(88)
			if _car_prev.has(car):
				var dtk := tk - float(_car_prev[car][1])
				if dtk > 0.002 and dtk < 0.2:
					var v_old := float(_car_speed.get(car, 0.0))
					_car_speed[car] = lerpf(v_old, pos.distance_to(_car_prev[car][0]) / dtk, 0.2)
					_car_vel[car] = (_car_vel.get(car, Vector3.ZERO) as Vector3).lerp((pos - (_car_prev[car][0] as Vector3)) / dtk, 0.2)
					_car_accel[car] = lerpf(float(_car_accel.get(car, 0.0)), (float(_car_speed[car]) - v_old) / dtk, 0.15)
					# backwards: the displacement against the car's nose (car space -z is forward: the cockpit's hood)
					var nose := -Vector3(b.decode_float(48), b.decode_float(52), b.decode_float(56))
					var dpos: Vector3 = pos - (_car_prev[car][0] as Vector3)
					_car_back[car] = dpos.dot(nose) < -0.3 * dtk
			if not _car_prev.has(car) or tk - float(_car_prev[car][1]) > 0.002:
				_car_prev[car] = [pos, tk]
			_cars[car] = b
			if _car_first_ms == 0:
				_car_first_ms = Time.get_ticks_msec()
			if not _live_frames.is_empty():
				_live_frames[-1]["cars"][car] = car_transform(b, _live_axes)
				if b.decode_u32(4) == 2 and _ev("FM3_ROT_KEYS") != "0":
					_rot_key(car, b)
				var h_: Array = _car_hist.get(car, [])  # (the last ~3 s, _loose_on_car)
				h_.append(_live_frames[-1]["cars"][car])
				if h_.size() > 180:
					h_.pop_front()
				_car_hist[car] = h_
			continue
		if magic != "FM3C":
			continue
		var director := int(b.decode_u32(12))
		if not _live_dirs.has(director):
			_live_dirs.append(director)
			print("world_view: live director %08X seen (camera vtable %08X, fov %.2f deg)%s" % [director, b.decode_u32(84),
				rad_to_deg(b.decode_float(80)), "" if _live_dirs.size() > 1 else " (following it; Tab = next)"])
		if _live_director == 0:
			_live_director = director
		if director == _live_director:
			latest = b
			_dir_vtable = int(b.decode_u32(84))
	_pf("packets", tpk_)
	if _fps_log_on:
		_pf_sum["packets_n"] = int(_pf_sum.get("packets_n", 0)) + (4000 - budget) * 1000
	var tlb_ := Time.get_ticks_usec()
	if _car_attached and _ev("FM3_LIB_THREAD") != "0":
		_library_step()
	elif not _library_queue.is_empty() and _car_attached:
		_attach_library_car(_library_queue.pop_front())
	_poll_liveries()
	tlb_ = _pf("lib_liveries", tlb_)
	if not _car_attached and _car_first_ms > 0 and Time.get_ticks_msec() - _car_first_ms > 500:
		var tat_ := Time.get_ticks_usec()
		_attach_cars()
		_pf("attach_cars", tat_)
	var main_view := _live_dirs.is_empty() or _live_director == _live_dirs[0]
	if _live_has_drawn and main_view and not _live_frames.is_empty():
		var tsd_ := Time.get_ticks_usec()
		_show_drawn(now)
		_pf("show_drawn", tsd_)
	else:
		# No drawn frames (an older game build), or another director (Tab: the mirror): its hand-off, newest only.
		if latest.is_empty():
			return
		_set_view(live_transform(latest, _live_axes))
		if _props != null:
			_props.show(INF)
		if _car_attached:
			var mv := {}
			for car in _car_inv:
				var b: PackedByteArray = _cars.get(car, PackedByteArray())
				if not b.is_empty():
					mv[car] = car_transform(b, _live_axes) * (_car_inv[car] as Transform3D)
			var wv := {}
			for car in _wheel_inv:
				if _wheels.has(car):
					var ws := []
					for k in 4:
						ws.append((_wheels[car][k] as Transform3D) * (_wheel_inv[car][k] as Transform3D))
					wv[car] = ws
			_update_live_cars(live_transform(latest, _live_axes), mv, wv, now)
		if _screens.is_empty():
			_cam.fov = rad_to_deg(latest.decode_float(80))
	_live_packets += 1
	if _live_packets == 1 and not _expo_old:
		_expo_L = -1.0
		_expo_live_n = -1  # (the frame being drawn may still be the start-up view's)  # (the exposure starts over on the game's view: not adapted to the start-up camera's)
	if Time.get_ticks_msec() - _live_last_ms > 5000:
		_live_last_ms = Time.get_ticks_msec()
		# (2026-12-05) the race state behind Godot's HUD / the game's overlay in a stage B race (the user's race showed
		# the game's overlay throughout: why, from this line)
		print("world_view: race: hud time %.2f (moved %d ms ago), clock %.2f (moved %d ms ago), started %s, laps %d / %d, running %s, feed tag %X, mode %d, grey %.2f, game draws %d" % [
			_race_hud_time, Time.get_ticks_msec() - _race_hud_ms, _race_clock, Time.get_ticks_msec() - _race_clock_ms,
			str(_race_started), _race_laps, _lap_total, str(_race_running()), _feed_tag, _feed_mode, _feed_grey, _feed_draws])
		if _ev("FM3_VP_LOG") == "1":
			# (2026-12-05: which SubViewports render; Tracy counted 11.3 viewport renders a frame in the triple race)
			var vps_ := []
			for v_ in root.find_children("*", "SubViewport", true, false):
				var sv_ := v_ as SubViewport
				if sv_.render_target_update_mode != SubViewport.UPDATE_DISABLED:
					vps_.append("%s/%s %dx%d mode %d" % [sv_.get_parent().name, sv_.name, sv_.size.x, sv_.size.y, sv_.render_target_update_mode])
			print("world_view: viewports rendering: %d: %s" % [vps_.size(), ", ".join(vps_)])
		var dust_n := 0
		for de_ in _fx_dust.values():
			dust_n += int(is_instance_valid(de_) and (de_ as GPUParticles3D).emitting)
		var ps_: PackedByteArray = _car_surf.get(_live_player, PackedByteArray())
		var names_ := []
		for sbyte in ps_:
			names_.append("%d%s" % [int(sbyte), ("(" + str(_surf_flags[int(sbyte)].get("name", "")) + ")") if int(sbyte) < _surf_flags.size() else ""])
		print("world_view: fx: %d dust emitters on; the player's wheel surfaces %s" % [dust_n, ", ".join(names_)])
		print("world_view: live camera ", _cam.global_transform if _screens.is_empty() else _screens[0]["camera"].global_transform,
			" (viewer %d fps, game frames every %.1f ms, shown %.1f ms behind)%s" % [Engine.get_frames_per_second(), _frame_dt * 1000,
			_live_delay() * 1000, " raw" if _live_raw else (" smooth %.1f" % _live_smooth if _live_smooth > 0.0 else "")])


# The game's drawn frames, interpolated: show the moment 1.5 game frames ago (host clock mapped by the smallest
# latency seen), blending camera, field of view and every car between the two frames around it, so the viewer's own
# frame rate never has to match the game's. --live-raw shows the newest frame as it is.
func _show_drawn(now: float) -> void:
	var tsm_ := Time.get_ticks_usec()
	var s: Dictionary
	if _props != null:
		_props.show(INF if _live_raw or _live_frames.size() < 2 else now - _clock_off - _live_delay() + _car_lead)
	if _live_raw or _live_frames.size() < 2:
		s = _sample(INF)
	else:
		# --live-smooth W (game frames; 0 = off): average two samples W game frames apart around the moment shown. The
		# game moves its cars by uneven steps on about 12% of its frames (+-4-9%, often alternating); W = 1 cancels
		# that frame-to-frame alternation, for W/2 game frames more delay.
		var t := now - _clock_off - _live_delay()
		if _ev("FM3_LIVE_MARGIN") == "1":
			_live_margin(t + 0.5 * _live_smooth * _frame_dt)
		if _live_smooth > 0.0:
			var h := 0.5 * _live_smooth * _frame_dt
			var a := _sample(t - h)
			var b := _sample(t + h)
			var mv := {}
			for car in a["moves"]:
				if b["moves"].has(car):
					mv[car] = (a["moves"][car] as Transform3D).interpolate_with(b["moves"][car] as Transform3D, 0.5)
			var wv := {}
			for car in a["wmoves"]:
				if b["wmoves"].has(car):
					var ws := []
					for k in 4:
						ws.append((a["wmoves"][car][k] as Transform3D).interpolate_with(b["wmoves"][car][k] as Transform3D, 0.5))
					wv[car] = ws
			s = {"cam": (a["cam"] as Transform3D).interpolate_with(b["cam"] as Transform3D, 0.5),
				"fov": 0.5 * (float(a["fov"]) + float(b["fov"])), "moves": mv, "wmoves": wv}
		else:
			s = _sample(t)
	_pf("sample", tsm_)
	var tvw_ := Time.get_ticks_usec()
	var cam: Transform3D = s["cam"]
	var moves: Dictionary = s["moves"]
	var own := _game_cam(cam, moves) if _game_cam_mode != "" else _own_cam(cam, moves, now - _clock_off - _live_delay())
	if not own.is_empty():
		cam = own["xf"]
	if _fl_path != "" and _fl_t0 > 0:
		var fc_ := cam
		var fm_: Dictionary = s["moves"]
		var fo_ := Transform3D()
		var fd_ := INF
		for car in fm_:
			var x_: Transform3D = (fm_[car] as Transform3D) * (_car_inv[car] as Transform3D).affine_inverse()
			if x_.origin.distance_squared_to(fc_.origin) < fd_ and (car == _player_car or not fm_.has(_player_car)):
				fd_ = x_.origin.distance_squared_to(fc_.origin)
				fo_ = x_
		_fl_row = PackedFloat64Array([_live_last_now, now, _clock_off, _live_delay(), float(_live_frames[-1]["t"]) if not _live_frames.is_empty() else 0.0,
			fc_.origin.x, fc_.origin.y, fc_.origin.z, fc_.basis.x.x, fc_.basis.x.y, fc_.basis.x.z, fc_.basis.y.x, fc_.basis.y.y, fc_.basis.y.z,
			fc_.basis.z.x, fc_.basis.z.y, fc_.basis.z.z, fo_.origin.x, fo_.origin.y, fo_.origin.z, fo_.basis.y.x, fo_.basis.y.y, fo_.basis.y.z,
			fo_.basis.z.x, fo_.basis.z.y, fo_.basis.z.z, float(_merge_in_car), _view_dt, _frame_dt])
	_set_view(cam)
	if _screens.is_empty():
		_cam.fov = clampf(float(own["fov"]) if not own.is_empty() else rad_to_deg(float(s["fov"])), 2.0, 170.0)  # (carried past a cut it left Godot's range)
	_pf("set_view", tvw_)
	if not _car_attached:
		return
	var tuc_ := Time.get_ticks_usec()
	_update_live_cars(cam, moves, s.get("wmoves", {}), now)
	_pf("update_cars", tuc_)


# The driving cameras on Godot's own car (2026-12-20, the user: "i'd recommend making the camera pure godot to make it smoother").
# The game's camera shakes by itself (its DriverCam / FollowCam noise, slip and bump layers, made for 30-60 fps): its 360 steps a
# second turn it up to ~4 px from one to the next, jitter at 360 Hz (tools/frame_log.py, LIVE.md). So from the game comes only
# where the camera sits on the car (every car's own seat, bonnet, chase distance; looking round; the field of view), measured
# at each step against that step's own car and smoothed; the motion is the shown car's. The smoothing (a one-euro filter per
# step) lets quick, meant moves through: below OWN_CAM_HZ only, rising with the mount's own steady speed (looking to the side).
# The smoothing by view (OWN_HZ): the cockpit's camera is the one that shakes; the others barely do, and the chase cameras' swing in
# corners is meant. Between steps the mount moves on at its own speed (it stood, then stepped: 0.2 px of judder).
# Replayed over each view's recorded steps (tools/camera_replay.py): the car in the picture moves 0.04-0.19 mm unevenly a frame (p95), with the
# game's camera shown as it comes 1.2-2.3 mm.
# First-person views sit on the body; the chase views on the car's place and heading, upright.
# Not driving (replays, fly-over, menus: other camera classes) the game's camera as before. F3 or FM3_OWN_CAM=0: the game's.
const OWN_CAMS := {0x8200206C: true, 0x82034FC4: true, 0x82001FF4: true, 0x82001F7C: true, 0x82001C74: false, 0x82001DB4: false}  # class -> on the body
var _own_cam_on := _ev("FM3_OWN_CAM") != "0"
const OWN_HZ := {0x8200206C: 0.8, 0x82034FC4: 0.8, 0x82001FF4: 4.0, 0x82001F7C: 4.0, 0x82001C74: 8.0, 0x82001DB4: 8.0}
var _own_hz := float(_ev("FM3_OWN_CAM_HZ")) if _ev("FM3_OWN_CAM_HZ") != "" else 0.0  # (0: by view)
var _own_vpos := Vector3.ZERO  # the smoothed mount's motion, per second
var _own_vrot := Vector3.ZERO
var _own_beta := float(_ev("FM3_OWN_CAM_BETA")) if _ev("FM3_OWN_CAM_BETA") != "" else 6.0
var _f3 := false
var _own_vt := 0
var _own_car = null
var _own_t := -INF  # the last step taken in
var _own_pos := Vector3.ZERO
var _own_rot := Quaternion.IDENTITY
var _own_fov := 1.0
var _own_rq := Quaternion.IDENTITY  # (the last step's mount, as it came)
var _own_rp := Vector3.ZERO
var _own_dpos := Vector3.ZERO  # the mount's own steady speed, m/s and rad/s
var _own_drot := Vector3.ZERO


# The car's frame: its place and axes, a proper rotation (the car's matrix may be mirrored: its move from the attach pose is not).
func _own_frame(move: Transform3D, car) -> Transform3D:
	return Transform3D(move.basis, move * ((_car_inv[car] as Transform3D).affine_inverse().origin))


func _own_level(f: Transform3D, car) -> Transform3D:
	# heading only, about the world's up: from where the car's own nose points
	var nose := f.basis * ((_car_inv[car] as Transform3D).affine_inverse().basis.z)
	return Transform3D(Basis(Vector3.UP, atan2(nose.x, nose.z)), f.origin)


func _own_cam(drawn: Transform3D, moves: Dictionary, shown: float) -> Dictionary:
	if not _own_cam_on or not OWN_CAMS.has(_live_vtable) or _live_frames.size() < 4 or _live_raw:
		_own_vt = 0
		return {}
	var body: bool = OWN_CAMS[_live_vtable]
	var known := _player_car != 0 and moves.has(_player_car)
	if known and _own_car != _player_car:
		_own_car = _player_car
		_own_vt = 0
	if not known and (_own_vt == 0 or not moves.has(_own_car)):
		# the player, when the game has not said: the car nearest the camera when a driving view begins, then kept
		var pd := INF
		_own_car = null
		for car in moves:
			var d := _own_frame(moves[car], car).origin.distance_squared_to(drawn.origin)
			if d < pd:
				pd = d
				_own_car = car
		if _own_car == null or pd > 400.0:
			_own_vt = 0
			return {}
		_own_vt = 0
	var hz: float = _own_hz if _own_hz > 0.0 else OWN_HZ[_live_vtable]
	var fresh := _own_vt != _live_vtable  # (another view: straight to its mount)
	_own_vt = _live_vtable
	# the steps since the last frame (the newest may still miss its cars)
	var first := _live_frames.size() - 2
	if not fresh:
		while first > 0 and float(_live_frames[first - 1]["t"]) > _own_t:
			first -= 1
	for i in range(first, _live_frames.size() - 1):
		var fr: Dictionary = _live_frames[i]
		var t := float(fr["t"])
		if not fresh and t <= _own_t or not (fr["cars"] as Dictionary).has(_own_car):
			continue
		# (the step's car placed as the sampled one is: the game's rotation slowly stops being an exact one, and set against the
		# world's origin that was 5 cm after 45 s)
		var mv := _move_at(fr["cars"][_own_car], fr["cars"][_own_car], _car_inv[_own_car], 0.0)
		var f := _own_frame(mv, _own_car)
		if not body:
			f = _own_level(f, _own_car)
		var rel: Transform3D = f.affine_inverse() * (fr["cam"] as Transform3D)
		var rq := rel.basis.get_rotation_quaternion()
		var fov := float(fr["fov"])
		if fov < 0.05 or fov > 2.8:
			continue  # (a step without a picture's field of view)
		if _fl_path != "" and _fl_t0 > 0:
			_fl_mount.append_array(PackedFloat64Array([t, rel.origin.x, rel.origin.y, rel.origin.z, rq.x, rq.y, rq.z, rq.w, f.origin.x, f.origin.y, f.origin.z,
				mv.basis.y.x, mv.basis.y.y, mv.basis.y.z, mv.basis.z.x, mv.basis.z.y, mv.basis.z.z, fov, float(_live_vtable)]))
		# (the game's camera cutting, e.g. to look back: a cut here too. Its own step to step, so a fast sweep stays a sweep)
		var cut := rq.angle_to(_own_rq) > 0.2 or rel.origin.distance_to(_own_rp) > 0.5
		_own_rq = rq
		_own_rp = rel.origin
		if fresh or cut or t - _own_t > 0.25:
			fresh = false
			_own_pos = rel.origin
			_own_rot = rq
			_own_fov = fov
			_own_dpos = Vector3.ZERO
			_own_drot = Vector3.ZERO
			_own_vpos = Vector3.ZERO
			_own_vrot = Vector3.ZERO
			_own_t = t
			continue
		var dt := maxf(t - _own_t, 1e-4)
		_own_t = t
		if rq.dot(_own_rot) < 0.0:
			rq = -rq
		var dp := rel.origin - _own_pos
		var dq := rq * _own_rot.inverse()
		var dr := Vector3(dq.x, dq.y, dq.z) * 2.0
		# one-euro: the mount's speed as its distance from the smoothed one shows it, itself smoothed (shake averages out)
		var kd := 1.0 - exp(-TAU * 1.5 * dt)
		_own_dpos = _own_dpos.lerp(dp, kd)
		_own_drot = _own_drot.lerp(dr, kd)
		var kp := 1.0 - exp(-TAU * (hz + _own_beta * 4.0 * _own_dpos.length()) * dt)
		var kr := 1.0 - exp(-TAU * (hz + _own_beta * 8.0 * maxf(_own_drot.length() - 0.01, 0.0)) * dt)
		_own_pos += dp * kp
		_own_rot = _own_rot.slerp(rq, kr).normalized()
		_own_vpos = dp * kp / dt
		_own_vrot = dr * kr / dt
		_own_fov = lerpf(_own_fov, fov, 1.0 - exp(-TAU * 1.5 * dt))
	var now_f := _own_frame(moves[_own_car], _own_car)
	if not body:
		now_f = _own_level(now_f, _own_car)
	var on := clampf(shown - _own_t, 0.0, 0.015)
	var xf := now_f * Transform3D(Basis((Quaternion(0.5 * on * _own_vrot.x, 0.5 * on * _own_vrot.y, 0.5 * on * _own_vrot.z, 1.0) * _own_rot).normalized()), _own_pos + _own_vpos * on)
	if xf.origin.distance_to(drawn.origin) > 3.0:
		_own_vt = 0  # (not this car's camera after all: the game's)
		return {}
	return {"xf": xf, "fov": rad_to_deg(_own_fov)}


# The game's own cameras computed here (2026-11-25), not taken from the stream: FM3_GAME_CAM = chase_near, chase_far,
# hood, bumper or cockpit (the stream still gives the car's pose; the camera is the viewer's). From the game's files
# (Media\Camera\CameraSettings.ini FollowLow/HighCam, HoodCam, BumperHighCam; gamedb CameraOverrides, CarPartPositions)
# and measured on the running game while its AI drove the CR-X (tools/research/camrec.ps1 + tools/camfit.py: the drawn
# camera in the car's frame, per camera class): chase near 82001C74 4.83 m behind / 1.82 up (2.08 above the ground =
# HeightMinAboveGround), far 82001DB4 5.24 / 2.03 (2.29), both aimed at a point ~1.44 above the car's origin (pitch
# -4.3 / -6.6 deg), yaw following the car through a spring (YRotSpringK 4.5, D 4.4, at most 2 rad/s) and the height
# through another (K 30, D 11.85), FOV 54.6 + 0.085 deg per m/s (55 -> 58.7 between 5 and 50 m/s); hood 82001FF4
# (0, 0.797, 0.78 ahead, FOV 53 fixed = HoodCam FOV0); bumper 82001F7C (0, 0.859, 1.225 ahead: 1.15 above the ground =
# BumperHighCam RestHeightAboveGround 1.1); cockpit 8200206C = CarPartPositions part 4 + CamCockpitOffset (x 0.361,
# y 0.815 measured = 0.3507 + 0.01, 0.5448 + 0.27), FOV 51.3. The car's frame: its matrix (z = backwards).
# Measured on one car (the CR-X): the chase distance's rule per car (the bounding box + RadiusOffsetGlobal?) is open.
var _game_cam_mode := _ev("FM3_GAME_CAM")
var _gc_yaw := INF
var _gc_yaw_v := 0.0
var _gc_h := INF
var _gc_h_v := 0.0
var _gc_prev_pos := Vector3.ZERO
var _gc_prev_t := 0
var _gc_speed := 0.0
var _gc_player = null
var _gc_yaw_t_prev := INF
# (Offsets in the viewer's car frame: the game's car frame + 0.27 m along z, the car node's origin against the game's
# matrix, measured with FM3_GAME_CAM_LOG=1: the game's near chase camera at (0.03, 1.81, 5.10), pitch -4.15 deg, held
# in the car's frame (its height and pitch barely move as the car pitches); only its yaw lags.)
const GAME_CAMS := {
	"chase_near": {"dist": 5.10, "h": 1.81, "pitch": -4.15, "fov0": 54.6, "fovk": 0.085},
	"chase_far": {"dist": 5.51, "h": 2.03, "pitch": -6.6, "fov0": 54.6, "fovk": 0.085},
	"hood": {"local": Vector3(0.0, 0.797, -0.51), "fov0": 53.0, "fovk": 0.0},
	"bumper": {"local": Vector3(0.0, 0.859, -0.955), "fov0": 54.6, "fovk": 0.085},
	"cockpit": {"local": Vector3(0.361, 0.815, 0.397), "fov0": 51.3, "fovk": 0.0},
}


# The game's camera layers (Media/Camera/CameraPhysics.xml, read from the game's own file so a mod of it applies): per
# camera a list of layers, each an input (here the deterministic ones: Gs_Longitudinal, Gs_Lateral; the Simplex / Sin
# noise shakes, slips, collisions and bumps are left out) through a three-point curve (mirrored: odd in the input)
# times Param (x, y, z) into an offset (CarSpaceXYZOffset metres; CarSpace / CameraSpaceYPROffset degrees: x yaw,
# y pitch, z roll), optionally through a damped spring (SpringK, SpringD). FollowCam's only such layer is a 2-5 cm lift
# under acceleration: its roll layers are noise.
const GC_LAYER_BLOCK := {"chase_near": "FollowCam", "chase_far": "FollowCam2", "cockpit": "DriverCam",
	"hood": "Hood", "bumper": "BumperHigh"}
var _gc_layers = null  # Array of layer dicts (with their spring state) for _game_cam_mode
var _gc_vel := Vector3.ZERO  # the car's velocity in its own frame (smoothed)
var _gc_acc := Vector3.ZERO  # its acceleration in G, car frame (smoothed)
var _gc_acc_derived := Vector3.ZERO  # (the same from the stream's positions)
# (the Gs inputs' gains, FM3_GAME_CAM_GGAIN="lon,lat". Measured live on the hood camera (FM3_GAME_CAM_LOG, the game's
# drawn camera against ours in the stream's car frame, 205 moving samples): the game's pitch does not follow our
# longitudinal G (0.00 deg per G; with the layer at gain 1 ours went 0.75 deg per G, rms 0.85 deg against 0.49 without),
# its yaw and roll follow the lateral G with the layers' signs but at ~0.6 of ours (yaw -0.40 vs -0.79, roll -0.33 vs
# -0.51 deg per G): our G from the stream's positions runs larger than the game's own. Defaults 0, 0.6.)
var _gc_gsign := Vector2(float(_ev("FM3_GAME_CAM_GGAIN").get_slice(",", 0)) if _ev("FM3_GAME_CAM_GGAIN") != "" else 0.0,
	float(_ev("FM3_GAME_CAM_GGAIN").get_slice(",", 1)) if _ev("FM3_GAME_CAM_GGAIN") != "" else 0.6)


func _gc_load_layers() -> Array:
	var out := []
	var path := _ev("FM3_CAMERA_XML")
	if path == "":
		path = ProjectSettings.globalize_path("res://").path_join("../../../FM3-files/game/Media/Camera/CameraPhysics.xml").simplify_path()
	if not FileAccess.file_exists(path) or not GC_LAYER_BLOCK.has(_game_cam_mode):
		return out
	var want: String = GC_LAYER_BLOCK[_game_cam_mode]
	var p := XMLParser.new()
	if p.open(path) != OK:
		return out
	var inside := false
	while p.read() == OK:
		if p.get_node_type() == XMLParser.NODE_ELEMENT_END and p.get_node_name() == want:
			break
		if p.get_node_type() != XMLParser.NODE_ELEMENT:
			continue
		if p.get_node_name() == want:
			inside = true
			continue
		if not inside or p.get_node_name() != "Layer":
			continue
		var a := {}
		for i in p.get_attribute_count():
			a[p.get_attribute_name(i)] = p.get_attribute_value(i)
		if a.get("Enabled", "0") != "1" or a.get("NoiseType", "") != "None":
			continue
		if not (a.get("InputType", "") in ["Gs_Longitudinal", "Gs_Lateral"]):
			continue
		if not (a.get("OutputType", "") in ["CarSpaceXYZOffset", "CarSpaceYPROffset", "CameraSpaceYPROffset"]):
			continue
		var curve := []
		if a.get("InputToParamMapping", "") == "ThreePoint":
			for k in 3:
				curve.append(float(a.get("InputToParamCurveInput%d" % k, "0")))
				curve.append(float(a.get("InputToParamCurveOutput%d" % k, "0")))
		out.append({"in": a["InputType"], "out": a["OutputType"], "curve": curve,
			"mir": a.get("InputToParamCurveMirrored", "0") == "1",
			"lo": float(a.get("InputClampMin", "-1e9")), "hi": float(a.get("InputClampMax", "1e9")),
			"param": Vector3(float(a.get("Param.x", "0")), float(a.get("Param.y", "0")), float(a.get("Param.z", "0"))),
			"sprung": a.get("Sprung", "0") == "1", "k": float(a.get("SpringK", "0")), "d": float(a.get("SpringD", "0")),
			"v": Vector3.ZERO, "dv": Vector3.ZERO})
	print("game_cam: %d CameraPhysics layers for %s from %s" % [out.size(), want, path])
	return out


static func _gc_curve(c: Array, x: float) -> float:
	if c.is_empty():
		return x
	if x <= c[2]:
		return lerpf(c[1], c[3], clampf((x - c[0]) / maxf(c[2] - c[0], 1e-5), 0.0, 1.0))
	return lerpf(c[3], c[5], clampf((x - c[2]) / maxf(c[4] - c[2], 1e-5), 0.0, 1.0))


# The layers' summed offsets this frame: {"xyz": car-space metres, "car_ypr", "cam_ypr": degrees}
func _gc_eval_layers(dt: float) -> Dictionary:
	var res := {"xyz": Vector3.ZERO, "car_ypr": Vector3.ZERO, "cam_ypr": Vector3.ZERO}
	if _gc_layers == null:
		_gc_layers = _gc_load_layers()
	for l in _gc_layers:
		# (Gs: longitudinal positive = accelerating forwards (the car's -z), lateral positive = towards the car's +x)
		var x: float = -_gc_acc.z * _gc_gsign.x if l["in"] == "Gs_Longitudinal" else _gc_acc.x * _gc_gsign.y
		x = clampf(x, l["lo"], l["hi"])
		var y: float
		if l["mir"]:
			y = signf(x) * _gc_curve(l["curve"], absf(x))
		else:
			y = _gc_curve(l["curve"], x)
		var target: Vector3 = l["param"] * y
		if l["sprung"] and dt < 0.5:
			# (semi-implicit, substepped: K up to ~1000 at 60 fps)
			var n := int(ceil(dt / 0.002))
			var h := dt / maxf(n, 1)
			for _i in n:
				l["dv"] += (l["k"] * (target - l["v"]) - l["d"] * l["dv"]) * h
				l["v"] += l["dv"] * h
		else:
			l["v"] = target
		var key := "xyz" if l["out"] == "CarSpaceXYZOffset" else ("car_ypr" if l["out"] == "CarSpaceYPROffset" else "cam_ypr")
		res[key] += l["v"]
	return res


static func _gc_ypr_basis(ypr_deg: Vector3) -> Basis:
	# yaw about y, pitch about x, roll about z (the camera looks along -z). The game's frames are left-handed (D3D):
	# into Godot's right-handed ones z is mirrored, which turns yaw and pitch around but not roll. Measured on the
	# game's recorded hood / bumper / cockpit cameras (tools/camrec.py; angles in the car's frame against the car's G):
	# they look up 0.7-0.95 deg per G of forward acceleration (the layers' pitch Param is negative) and the hood yaws
	# -0.52 / rolls -0.78 deg per G towards +x (its yaw Param positive, its roll Param negative).
	return Basis(Vector3.UP, deg_to_rad(-ypr_deg.x)) * Basis(Vector3.RIGHT, deg_to_rad(-ypr_deg.y)) * Basis(Vector3.BACK, deg_to_rad(ypr_deg.z))


func _game_cam(drawn: Transform3D, moves: Dictionary) -> Dictionary:
	if not GAME_CAMS.has(_game_cam_mode):
		return {}
	# the player: the car nearest the game's own camera when this starts, then kept (an AI car passing close to the
	# camera must not take it over)
	var player = _gc_player
	if player == null or not moves.has(player):
		var pd := INF
		for car in moves:
			if not _car_inv.has(car):
				continue
			var o: Vector3 = (moves[car] as Transform3D) * ((_car_inv[car] as Transform3D).affine_inverse().origin)
			if o.distance_to(drawn.origin) < pd:
				pd = o.distance_to(drawn.origin)
				player = car
		if player == null:
			return {}
		_gc_player = player
	var m: Transform3D = (moves[player] as Transform3D) * (_car_inv[player] as Transform3D).affine_inverse()
	var now := Time.get_ticks_usec()
	var dt := 0.016 if _gc_prev_t == 0 else clampf((now - _gc_prev_t) / 1e6, 1e-4, 0.1)
	if _gc_prev_t != 0 and m.origin.is_equal_approx(_gc_prev_pos):
		dt = 1e-6  # (the world stopped: the game's camera stops with it, its springs as they were)
	if _gc_prev_t != 0 and dt > 1e-5:
		var spd := _player_speed if _player_speed >= 0.0 else m.origin.distance_to(_gc_prev_pos) / dt  # (the car's own speed, FM3E v5)
		_gc_speed = lerpf(_gc_speed, spd, 1.0 - exp(-dt * 5.0))
		# the acceleration in the car's frame, in G (world velocity's change, then into the car's axes: so a corner's
		# centripetal pull shows as lateral G)
		var vel := (m.origin - _gc_prev_pos) / dt
		var acc_w := (vel - _gc_vel) / dt / 9.81
		_gc_vel = vel
		var acc_c := m.basis.orthonormalized().inverse() * acc_w
		_gc_acc_derived = _gc_acc_derived.lerp(acc_c.clamp(Vector3(-3, -3, -3), Vector3(3, 3, 3)), 1.0 - exp(-dt * 8.0))
		# the game's own acceleration (FM3E v8: the physics object's, in the car's frame) when the stream has it, into
		# this frame (z backwards) in G; FM3_GAME_CAM_ACC=derived: the positions' second difference as before
		if _player_acc_ok and _ev("FM3_GAME_CAM_ACC") != "derived":
			var ga := Vector3(_player_acc.x, _player_acc.y, -_player_acc.z) / 9.81
			_gc_acc = _gc_acc.lerp(ga.clamp(Vector3(-3, -3, -3), Vector3(3, 3, 3)), 1.0 - exp(-dt * 8.0))
		else:
			_gc_acc = _gc_acc_derived
		if _ev("FM3_ACC_LOG") != "" and Engine.get_frames_drawn() % 6 == 0:
			print("acc_log: derived %s stream %s" % [_gc_acc_derived, Vector3(_player_acc.x, _player_acc.y, -_player_acc.z) / 9.81])
	_gc_prev_t = now
	_gc_prev_pos = m.origin
	var c: Dictionary = GAME_CAMS[_game_cam_mode]
	var fov := float(c["fov0"]) + float(c["fovk"]) * _gc_speed
	var lay := _gc_eval_layers(dt) if _ev("FM3_GAME_CAM_NO_LAYERS") == "" else {"xyz": Vector3.ZERO, "car_ypr": Vector3.ZERO, "cam_ypr": Vector3.ZERO}
	if c.has("local"):
		# rigid on the car: at the local point, looking along the car's forward (-z) axis; then the layers' offsets
		var p: Vector3 = m * ((c["local"] as Vector3) + (lay["xyz"] as Vector3))
		var back := (m.basis * Vector3(0, 0, 1)).normalized()
		var cup := (m.basis * Vector3(0, 1, 0)).normalized()
		var right := cup.cross(back).normalized()
		var b := Basis(right, back.cross(right), back) * _gc_ypr_basis(lay["car_ypr"] + lay["cam_ypr"])
		if _ev("FM3_GAME_CAM_LOG") != "" and Engine.get_frames_drawn() % 6 == 0:
			# (the game's drawn camera's and ours as pitch / yaw / roll in the car's frame, degrees, with the car's G)
			var mb := m.basis.orthonormalized().inverse()
			var ang := func(bb: Basis) -> Vector3:
				var f: Vector3 = mb * (-bb.z)
				var r: Vector3 = mb * bb.x
				return Vector3(rad_to_deg(asin(clampf(f.y, -1, 1))), rad_to_deg(atan2(-f.x, -f.z)), rad_to_deg(atan2(r.y, r.x)))
			print("game_cam_ang: t %.3f glon %.3f glat %.3f game %s ours %s" % [Time.get_ticks_msec() / 1000.0, -_gc_acc.z, _gc_acc.x,
				ang.call(drawn.basis), ang.call(b)])
		return {"xf": Transform3D(b, p), "fov": fov}
	# chase: held in the car's frame, its yaw lagging the car's heading through a damped spring (YRotSpringK 4.5,
	# YRotSpringD 4.4, YRotMaxSpeed 2 rad/s): the offset turned about the car's up axis by the lag
	var bwd := m.basis * Vector3(0, 0, 1)
	var yaw_t := atan2(bwd.x, bwd.z)
	if _gc_yaw == INF:
		_gc_yaw = yaw_t
	var dy := wrapf(yaw_t - _gc_yaw, -PI, PI)
	# (damped towards the car's own yaw rate x YRotCarDampScale 0.76, not towards rest: with plain damping the
	# camera swung out 0.95-1.5 m in a corner where the game's goes 0.34-0.63)
	var car_rate := 0.0 if _gc_yaw_t_prev == INF else wrapf(yaw_t - _gc_yaw_t_prev, -PI, PI) / dt
	_gc_yaw_t_prev = yaw_t
	_gc_yaw_v += (4.5 * dy + 4.4 * (0.76 * car_rate - _gc_yaw_v)) * dt
	_gc_yaw_v = clampf(_gc_yaw_v, -2.0, 2.0)
	_gc_yaw += _gc_yaw_v * dt
	var lag := wrapf(_gc_yaw - yaw_t, -PI, PI)
	# (in the frame of m itself, as FM3_GAME_CAM_LOG measures; a mirrored m only flips the lag's side)
	var turn := Basis(Vector3.UP, lag)
	var local := turn * Vector3(0.0, float(c["h"]), float(c["dist"])) + (lay["xyz"] as Vector3)
	var p := m * local
	var pr := deg_to_rad(float(c["pitch"]))
	var dir := (m.basis * (turn * Vector3(0.0, sin(pr), -cos(pr)))).normalized()
	var xf := Transform3D(Basis(), p).looking_at(p + dir, (m.basis * Vector3.UP).normalized())
	xf.basis = xf.basis * _gc_ypr_basis(lay["car_ypr"] + lay["cam_ypr"])
	if _ev("FM3_GAME_CAM_LOG") != "" and Engine.get_frames_drawn() % 30 == 0:
		# (the game's drawn camera and ours in the car's frame, to tune the rig)
		var mi := m.affine_inverse()
		var gl := mi * drawn.origin
		var ol := mi * xf.origin
		var gf := mi.basis * (-drawn.basis.z)
		var of_ := mi.basis * (-xf.basis.z)
		print("game_cam: speed %.1f game pos %s dir %s | ours pos %s dir %s" % [_gc_speed, gl, gf.normalized(), ol, of_.normalized()])
	return {"xf": xf, "fov": fov}


# The cars' state each frame from the moves of the moment shown (also from the hand-off path, where the game sends no
# drawn frames, e.g. on the frozen grid: there has_live, the brake lights, the in-car switch and the wheel blur never
# ran, 2026-11-24): cockpit / exterior, lights, the player's live cube, part placement, mirrors.
var _parts_key := []  # (player, in car, steering mode, _parts_gen when the parts' in-car state was last set)
var _parts_gen := 0  # (+1 whenever _car_parts changes)


var _native = null  # FM3Live (our Godot build's module), false when absent
var _native_gen := -1
var _native_single := []  # the parts with a turning gauge, placed in GDScript


func _fm3_live():
	if _native == null:
		_native = false
		if ClassDB.class_exists("FM3Live") and _ev("FM3_NATIVE") != "0":
			_native = ClassDB.instantiate("FM3Live")
			print("world_view: FM3Live (C++) places the cars' parts")
			if _ev("FM3_PLACE_DIRECT") == "1" and _native.has_method("set_direct"):
				_native.call("set_direct", true)  # (the plain parts' transforms straight to the RenderingServer; FM3_PLACE_TOGGLE)
				print("world_view: FM3Live: plain parts placed directly in the RenderingServer")
	return _native if _native else null


func _update_live_cars(cam: Transform3D, moves: Dictionary, wmoves: Dictionary, now: float) -> void:
	# The cockpit (PLAN-CARS phase 4): in the game's in-car views (CCamDriver 0x8200206C, CCamCockpit 0x82034FC4) the
	# player car (the one nearest the camera) shows its cockpit model instead of its body and wheels.
	var tuc0_ := Time.get_ticks_usec()  # (2026-12-05: the cars' update split in the fps log: cars_state, cars_fx, cars_parts, cars_shade)
	var player := -1
	var pdist := INF
	_drawn_car_pos.clear()
	for car in moves:
		var o: Vector3 = (moves[car] as Transform3D) * ((_car_inv[car] as Transform3D).affine_inverse().origin)
		_drawn_car_pos[car] = o
		if o.distance_to(cam.origin) < pdist:
			pdist = o.distance_to(cam.origin)
			player = car
	# (2026-12-20: in the driving views the player's own car as the game says: behind it, a rival alongside was nearer)
	if _player_car != 0 and moves.has(_player_car) and OWN_CAMS.has(_live_vtable):
		player = _player_car
		pdist = (_drawn_car_pos[player] as Vector3).distance_to(cam.origin)
	# (the drawn view's camera class; 0 on a frozen Free Play race, where the followed director's says in-car: the
	# RSX's cockpit stayed hidden behind its exterior model's dark cabin, dash 11 against the game's 69, 2026-11-30)
	var vt_ := _live_vtable if _live_vtable != 0 else _dir_vtable
	var in_car := vt_ == 0x8200206C or vt_ == 0x82034FC4
	if _ev("FM3_INCAR_DEBUG") == "1" and Engine.get_frames_drawn() % 60 == 0:
		print("world_view: in-car debug: vtable %08X in_car %s player %08X (%s) at %.2f m, %d cars moving" % [_live_vtable, str(in_car), player, _car_names.get(player, {}).get("name", "?"), pdist, moves.size()])
	if _cam != null:
		# (in-car the roof lining is nearer the eyes than the scenes' 0.3 m near plane: it was cut away, the sky showing
		# through, user report 2026-11-27; 5 cm in the in-car views, as the game draws them close)
		if _cam_near_base < 0.0:
			_cam_near_base = _cam.near
		_cam.near = 0.05 if in_car else _cam_near_base
	if in_car != _view_in_car_said:
		# (2026-12-08: the view's kind for the tests: <out>.view holds 1 in-car, 0 not (stageb_exit.ps1 -InCar presses RB
		# until it reads 1: the game keeps its last camera across boots, so a fixed two presses landed on either))
		_view_in_car_said = in_car
		print("world_view: view in-car %s" % str(in_car))
		if _out != "":
			var vf_ := FileAccess.open(_out + ".view", FileAccess.WRITE)
			if vf_ != null:
				vf_.store_string("1" if in_car else "0")
				vf_.close()
	if in_car != _was_in_car and _world_env != null:
		_was_in_car = in_car
		_world_env.environment.tonemap_exposure = _base_exposure * (_in_car_exposure() if in_car else 1.0)
	_update_lights(player)
	_update_fp_steer()
	_damage_update()
	_update_engine_audio(player, moves)
	_hud_feed(player, moves)
	tuc0_ = _pf("cars_state", tuc0_)
	# (2026-12-13, the game's own switch painted on its cars (BoolConstant 130, work cubeprobe): in the race every car reads the track's
	# fixed cube, the player's too in the cockpit view. So there the live cube is neither read nor drawn. FM3_INCAR_CUBE=1: as before)
	var cube_in_ := in_car and _ev("FM3_INCAR_CUBE") != "1"
	if (player != _live_player or cube_in_ != _live_in_car) and not _live_cube_cams.is_empty():
		_live_player = player
		_live_in_car = cube_in_
		for c_ in _car_shader_mats:
			for sm_ in _car_shader_mats[c_]:
				(sm_ as ShaderMaterial).set_shader_parameter("has_live", (c_ == player and not _live_in_car) or _ai_live(sm_))
				if _ai_live(sm_):  # (the AI branch damps by StaticEnvLightmapDampner 0.5: AI paint 13.28 -> 13.10; FM3_AI_DAMP)
					(sm_ as ShaderMaterial).set_shader_parameter("lm_dampen_live", 0.3 if c_ == player else (float(_ev("FM3_AI_DAMP")) if _ev("FM3_AI_DAMP") != "" else 0.5))
	# (the parts' in-car state only changes with the player, the view, the steering mode or new parts: set then, not
	# every frame; ~800 parts with string tests and a shadow-setting call each, RENDERER-OPTIMIZATION.md 7)
	var parts_key := [player, in_car, _steer_mode, _parts_gen]
	_merge_player = player  # (the merges follow the player and view of this frame, _body_merge_sync)
	_merge_in_car = in_car
	var parts_dirty := parts_key != _parts_key
	_parts_key = parts_key
	var no_body_shadow := _ev("FM3_INCAR_BODY_SHADOW") == "0"
	for part in (_car_parts if parts_dirty else []):
		var mine: bool = int(part[1]) == player and in_car
		var gi := part[0] as GeometryInstance3D
		if bool(part[5]):
			gi.visible = mine and not (_steer_mode == "off" and part[7] != null and part[7].get("gauge") == "steering") and not gi.has_meta("fm3_hidden")
			if COCKPIT_PRT and mine:
				# (the cockpit's own roof edge and pillars shade it; its glass does not: the windscreen darkened the dash)
				var nm_ := String(gi.name)
				gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if (nm_.contains("window") or nm_.contains("glass") or nm_.contains("mirror") or CABIN_SUN) else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		else:
			# (the body stays as a shadow caster only: its roof and doors still shade the cabin, as in the game)
			var own: int = part[6]
			# Meshes that cast no shadow (glass, the exterior model's own low-detail interior and dash) are hidden outright:
			# as SHADOWS_ONLY they would stay drawn, the outside view's dash over the cockpit's. The body's windows too
			# (material 'window', not in CAR_MERGE_SKIP: they cast): in-car the windscreen shaded the whole dash where the
			# sun shines in, the RSX's on RoadAtlanta ~1/6 of the game's (2026-11-30).
			var nm_l := String(gi.name).to_lower()
			if nm_l.contains("_window") or nm_l.contains("glass") or no_body_shadow:
				own = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if own != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
				gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY if mine else own
				if CABIN_SUN:
					gi.layers = (gi.layers | PLAYER_SHADOW_LAYER) if mine else (gi.layers & ~PLAYER_SHADOW_LAYER)
			elif int(part[3]) < 0:
				gi.visible = not mine
	if COCKPIT_PRT and in_car and not _prt_logged:
		_prt_logged = true
		var cnt := {}
		for part in _car_parts:
			if int(part[1]) == player:
				var k_ := "%s %d vis %s" % ["cockpit" if bool(part[5]) else "body", int((part[0] as GeometryInstance3D).cast_shadow), str((part[0] as GeometryInstance3D).visible)]
				cnt[k_] = int(cnt.get(k_, 0)) + 1
		print("world_view: in-car shadow casters of the player's car: ", cnt)
		if _ev("FM3_INCAR_DEBUG") == "1":
			# (tests: each cockpit part of the player's car, its visibility, material and distance from the eye; its mirrors)
			print("world_view: in-car debug: player %08X %s, %d mirrors registered (%d for it)" % [player, _car_names.get(player, {}).get("name", "?"), _mirrors.size(), _mirrors.filter(func(mr): return mr["car"] == player).size()])
			for part in _car_parts:
				if int(part[1]) == player and bool(part[5]):
					var gi2 := part[0] as GeometryInstance3D
					var mat_ = (gi2 as MeshInstance3D).get_surface_override_material(0) if gi2 is MeshInstance3D and (gi2 as MeshInstance3D).get_surface_override_material_count() > 0 else null
					var desc := "none"
					if mat_ is ShaderMaterial:
						desc = String((mat_ as ShaderMaterial).shader.resource_path).get_file()
					elif mat_ != null:
						desc = mat_.get_class()
					print("  %s vis %s mat %s dist %.2f" % [gi2.name, str(gi2.visible), desc, (gi2.global_transform * (gi2 as MeshInstance3D).get_aabb().get_center()).distance_to(cam.origin)])
	_cars_gone_update()
	_fx_update(moves, wmoves)
	tuc0_ = _pf("cars_fx", tuc0_)
	_crowd_cheer_update()
	var tcp_ := _pf("cp_cheer", tuc0_)
	if _ev("FM3_WHEEL_PIN") != "0":
		_pin_wheels(moves, wmoves)
	tcp_ = _pf("cp_pin", tcp_)
	_spun.clear()
	if (_feed_tag & 0x100) != 0 and _ev("FM3_WHEEL_SPIN") != "0":
		_spin_wheels(moves, wmoves)
	tcp_ = _pf("cp_spin", tcp_)
	if _ev("FM3_WHEEL_REL") == "1" and wmoves.has(player) and moves.has(player) and Time.get_ticks_msec() - _wheel_rel_ms > 500:
		# (debug, 2026-12-05 "the wheels move further than the cars": each wheel's centre in the body's frame now, against
		# at attach time (body axes, m), and the car's speed)
		_wheel_rel_ms = Time.get_ticks_msec()
		var a0_ := (_car_inv[player] as Transform3D).affine_inverse()
		var an_ := (moves[player] as Transform3D) * a0_
		var parts_ := []
		for k_ in 4:
			var w0_ := (_wheel_inv[player][k_] as Transform3D).affine_inverse().origin
			var wn_ := (wmoves[player][k_] as Transform3D) * w0_
			var d_ := an_.affine_inverse() * wn_ - a0_.affine_inverse() * w0_
			parts_.append("(%.3f %.3f %.3f)" % [d_.x, d_.y, d_.z])
		print("world_view: wheel rel: speed %.1f m/s, wheels' shift in the body frame %s" % [float(_car_speed.get(player, 0.0)), " ".join(parts_)])
	if _ev("FM3_WHEEL_LOG") == "1" and wmoves.has(player) and moves.has(player):
		# (debug: the player's wheel 0 relative to its body, between two viewer frames: its turn, and the car's speed;
		# logged every 2 s)
		var wb: Basis = ((moves[player] as Transform3D).basis.orthonormalized().inverse() * (wmoves[player][0] as Transform3D).basis.orthonormalized())
		if _wheel_log_basis != Basis() and Time.get_ticks_msec() - _wheel_log_ms > 2000:
			_wheel_log_ms = Time.get_ticks_msec()
			var rel := _wheel_log_basis.inverse() * wb
			print("world_view: wheel log: player %08X wheel 0 turned %.2f deg in one viewer frame, speed %.1f m/s, wheel parts %d" % [player, rad_to_deg(rel.get_rotation_quaternion().get_angle()), float(_car_speed.get(player, 0.0)), _car_parts.filter(func(p): return int(p[1]) == player and int(p[3]) >= 0).size()])
		_wheel_log_basis = wb
	# (2026-12-05, script cost) With our Godot build's FM3Live module (frame-ir engine/modules/fm3live) the parts are
	# placed in C++: handed over when they change, one place() a frame; the turning gauges (needles, the cockpit's
	# steering) stay here. The official exe (no module) or FM3_NATIVE=0: the GDScript loop below.
	if _wskin_gen != _parts_gen:
		_wskin_gen = _parts_gen
		_wheel_skins_update()
		_native_gen = -1  # (the baked parts leave the native list)
	_body_merge_poll()
	# (2026-12-08: the full scan of the parts when something changed, when a damaged car's wait ends, and every 600 frames;
	# every 60 frames it was ~0.05 ms a frame on average)
	var recheck_ := _bmerge_recheck_ms > 0 and Time.get_ticks_msec() >= _bmerge_recheck_ms
	if recheck_:
		_bmerge_recheck_ms = 0
	# (2026-12-09: not while a library car's set-up is spread over frames, _lib_attaching: its parts arrive a slice a frame;
	# the scans run once it is complete)
	if not _lib_attaching and (_bmerge_gen != _parts_gen or _bmerge_pending or recheck_ or (_frames % 600 == 7 and _body_merge_on() and not _race_running())):
		# (when the parts change, and once a second (2026-12-20: not while racing, 3.5 ms of nothing new each time): a car whose parts were not mergeable yet, e.g. before its lamps were
		# registered, or that a toggle turned back on)
		_bmerge_gen = _parts_gen
		_body_merge_update()
	var native_ = _fm3_live()
	if native_ != null:
		if _lib_attaching:
			pass  # (the parts list rebuilt once the car being set up is complete)
		elif _native_gen != _parts_gen and native_.has_method("set_parts_from"):
			# (2026-12-08: the list built in C++, the gauge parts returned)
			_native_gen = _parts_gen
			_native_single = native_.call("set_parts_from", _car_parts)
		elif _native_gen != _parts_gen:
			_native_gen = _parts_gen
			var ns_ := []
			var cs_ := PackedInt64Array()
			var os_ := []
			var ws_ := PackedInt32Array()
			var bs_ := PackedInt32Array()
			_native_single = []
			for part in _car_parts:
				if part[7] != null:
					_native_single.append(part)
					continue
				if ((part[0] as Node).has_meta("fm3_wskin_mesh") or (part[0] as Node).has_meta("fm3_bmerge_mesh")) and (part[0] as MeshInstance3D).mesh == null:
					continue  # (in its car's wheel skin or merged body)
				ns_.append(part[0])
				cs_.append(int(part[1]))
				os_.append(part[2])
				ws_.append(int(part[3]))
				bs_.append(int(part[4]) if int(part[4]) >= 0 and int(part[4]) < 2 else -1)
			native_.call("set_parts", ns_, cs_, os_, ws_, bs_)
		tcp_ = _pf("cp_setparts", tcp_)
		var wm_eff := wmoves
		if not _spun.is_empty():
			wm_eff = wmoves.duplicate()
			for c_ in _spun:
				wm_eff[c_] = _spun[c_]
		native_.call("place", moves, wm_eff, _car_speed)
		tcp_ = _pf("cp_place", tcp_)
		_body_merge_sync(moves, wmoves)
		tcp_ = _pf("cp_merge", tcp_)
		_wheel_skins_sync(wmoves)
		for part in _native_single:
			if not (part[0] as Node3D).visible or not moves.has(part[1]):
				continue
			(part[0] as Node3D).global_transform = (moves[part[1]] as Transform3D) * needle_turn(part[7], part[1]) * (part[2] as Transform3D)
	else:
		_body_merge_sync(moves, wmoves)
		_wheel_skins_sync(wmoves)
		for part in _car_parts:
			if not (part[0] as Node3D).visible:
				continue  # (hidden: the cockpits outside the in-car view, ~half the parts; placed again once shown, the state above
				# is set first)
			var wk: int = part[3]
			if int(part[4]) >= 0:
				# Wheel motion blur: the game's blurred wheel meshes fade in between 4 and 14 m/s (fully blurred at the 67 km/h
				# of the captured race), the sharp rim and spokes out.
				var blur := _blur_test if _blur_test >= 0.0 else smoothstep(4.0, 14.0, float(_car_speed.get(part[1], 0.0)))
				if int(part[4]) < 2:
					(part[0] as GeometryInstance3D).transparency = (1.0 - blur) if int(part[4]) == 1 else blur
			if wk >= 0 and wmoves.has(part[1]):
				var wm_: Array = wmoves[part[1]]
				if _spun.has(part[1]):
					wm_ = _spun[part[1]]  # (spun in stage B; the calipers are body parts, wk -1, at attach)
				(part[0] as Node3D).global_transform = (wm_[wk] as Transform3D) * (part[2] as Transform3D)
			elif moves.has(part[1]):
				var turn := Transform3D.IDENTITY
				if part[7] != null and (part[0] as Node3D).visible:
					turn = needle_turn(part[7], part[1])
				(part[0] as Node3D).global_transform = (moves[part[1]] as Transform3D) * turn * (part[2] as Transform3D)
	tuc0_ = _pf("cars_parts", tuc0_)
	_shade_update(moves, player)
	_shade_px_update(moves, player)
	_cabin_update(moves, player, in_car)
	if moves.has(player) and _car_inv.has(player):
		_hm_player_c = (moves[player] as Transform3D) * ((_car_inv[player] as Transform3D).affine_inverse().origin)
	_update_mirrors(player, in_car, cam)
	tuc0_ = _pf("cars_shade", tuc0_)
	if not _live_cube_cams.is_empty() and not (_live_in_car and _ev("FM3_AI_LIVE") == ""):
		# the live reflection cube follows the player car (the car nearest the camera), 0.8 m above its origin
		var pc := Vector3.ZERO
		var pd := INF
		for car in moves:
			var o: Vector3 = (moves[car] as Transform3D) * ((_car_inv[car] as Transform3D).affine_inverse().origin)
			if o.distance_to(cam.origin) < pd:
				pd = o.distance_to(cam.origin)
				pc = o
		if pd < INF:
			_place_live_cube(pc + Vector3(0, 0.8, 0))
	if _live_log != null:
		# What this viewer frame shows: the camera and the car nearest to it (the one it follows).
		var best := -1
		var best_d := INF
		var best_o := Vector3.ZERO
		var best_b := Basis()
		for car in moves:
			var o: Vector3 = (moves[car] as Transform3D) * ((_car_inv[car] as Transform3D).affine_inverse().origin)
			var d := o.distance_to(cam.origin)
			if d < best_d:
				best_d = d
				best = car
				best_o = o
				best_b = (moves[car] as Transform3D).basis.orthonormalized()
		# (2026-12-17: + the followed car's forward and up axes as shown, for its turning per frame: tools/live_smoothness.py)
		_live_log.store_line("%.6f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f" % [now, cam.origin.x, cam.origin.y,
			cam.origin.z, best_o.x, best_o.y, best_o.z, best_b.z.x, best_b.z.y, best_b.z.z, best_b.y.x, best_b.y.y, best_b.y.z])


# (2026-12-16) The tick stream's cars (FM3K version 2, FM3 FM3_LIVE_PHYSPOS): the position is the physics step's own (360 a
# second), the rows the drawn body's, which the game rewrites ~125 times a second, each a copy of an earlier step; rotAge
# (bytes 80-83) = that step's moment minus the packet's. Each new set of rows is a keyframe at its own moment: the frames
# stored since the last keyframe get their rows blended between the two (FM3_ROT_KEYS=0: the rows held, as sent).
var _rot_keys := {}  # car -> [moment (frame timeline), Basis of the game's rows]


func _rot_key(car: int, b: PackedByteArray) -> void:
	var rows := Basis(Vector3(b.decode_float(16), b.decode_float(20), b.decode_float(24)), Vector3(b.decode_float(32), b.decode_float(36), b.decode_float(40)),
		Vector3(b.decode_float(48), b.decode_float(52), b.decode_float(56)))
	var t_now := float(_live_frames[-1]["t"])
	var t_r := t_now + b.decode_float(80)
	var k_ = _rot_keys.get(car)
	if k_ != null and (k_[1] as Basis).is_equal_approx(rows):
		return
	_rot_keys[car] = [t_r, rows]
	if k_ == null or t_r <= float(k_[0]) or rows.determinant() < 0.5:
		return
	var t0 := float(k_[0])
	var b0 := (k_[1] as Basis).orthonormalized()
	var b1 := rows.orthonormalized()
	var sc := Vector3(_live_axes[0], _live_axes[1], _live_axes[2])
	for i in range(_live_frames.size() - 2, -1, -1):
		var f_: Dictionary = _live_frames[i]
		var t := float(f_["t"])
		if t <= t0:
			break
		if not f_["cars"].has(car):
			continue
		var bb := b0.slerp(b1, clampf((t - t0) / (t_r - t0), 0.0, 1.0))
		var xf := f_["cars"][car] as Transform3D
		f_["cars"][car] = Transform3D(Basis(bb.x * sc, bb.y * sc, bb.z * sc), xf.origin)


# How far behind the game the viewer shows it: 1.5 game frames (so the frame after the moment has arrived), plus half
# the smoothing width, plus 2 ms.
func _live_delay() -> float:
	if _live_delay_frames < 0.0:
		# (FM3_LIVE_DELAY=<game frames>, 2026-12-16: the base delay before the smoothing's half; 1.5 by default)
		_live_delay_frames = float(_ev("FM3_LIVE_DELAY")) if _ev("FM3_LIVE_DELAY") != "" else 1.5
		if _ev("FM3_LIVE_SMOOTH") != "":
			_live_smooth = float(_ev("FM3_LIVE_SMOOTH"))  # (as --live-smooth)
			_live_smooth_set = true
	# (the tick stream, frames under 5 ms apart (FM3's default since 2026-12-16): 4 steps, ~14.5 ms behind with the smoothing
	# (35 ms at the drawn 60 Hz frames); measured in-car on Suzuka: 8 steps camera step jitter p95 3.7-4.5 %, 4 steps 2.5-3.5 %
	# (the drawn frames 9-10 %), the cars as steady; FM3_LIVE_DELAY_TICK=<steps>)
	if _frame_dt < 0.005 and _ev("FM3_LIVE_DELAY") == "":
		# (2026-12-17: with the extrapolation on, 0 steps and no smoothing: 2.0 ms behind, as steady as 4 steps without it
		# (14.5 ms) and as 1 step smoothed (6.2 ms), LIVE.md; else 4 steps)
		var xon_ := _extrap_limit() > 0.0
		if xon_ and not _live_smooth_set and _ev("FM3_LIVE_DELAY_TICK") == "":
			_live_smooth = 0.0
		var dk_ := float(_ev("FM3_LIVE_DELAY_TICK")) if _ev("FM3_LIVE_DELAY_TICK") != "" else (0.0 if xon_ else 4.0)
		return _frame_dt * (dk_ + 0.5 * _live_smooth) + 0.002 - (_live_lead() if xon_ else 0.0)
	return _frame_dt * (_live_delay_frames + 0.5 * _live_smooth) + 0.002


var _live_delay_frames := -1.0
var _lead_ms := -1.0


# (2026-12-17) FM3_LIVE_LEAD=<ms>: the moment shown that much past the moment the frame is built, the extrapolation
# carrying the cars and camera there: a frame reaches the screen about one viewer frame after it is built, so with a lead
# of about that the picture shows the game's state as of when it is seen. Default 6 (4 ms past the newest step, "shown
# -4.0 ms behind"; with the span of 8 and the 30 ms cap as steady as no lead, LIVE.md); 0 = off (2 ms behind)
func _live_lead() -> float:
	if _lead_ms < 0.0:
		_lead_ms = float(_ev("FM3_LIVE_LEAD")) if _ev("FM3_LIVE_LEAD") != "" else 6.0
	return minf(_lead_ms, _extrap_limit() - 1.0) * 0.001 if _lead_ms > 0.0 else 0.0
# (2026-12-16) the slack between the latest moment the shown frame needs and the newest game frame, ms, per 5 s:
# how much of the delay is spare (FM3_LIVE_MARGIN=1 prints it)
var _lm_vals := PackedFloat32Array()
var _lm_t := 0


func _live_margin(need_t: float) -> void:
	if _live_frames.is_empty():
		return
	var newest_ := -INF
	for f_ in _live_frames.slice(-8):
		newest_ = maxf(newest_, float(f_["t"]))
	_lm_vals.append((newest_ - need_t) * 1000.0)
	if Time.get_ticks_msec() - _lm_t > 5000:
		_lm_t = Time.get_ticks_msec()
		var v := _lm_vals.duplicate()
		v.sort()
		var n := v.size()
		var late := 0
		for x in v:
			late += int(x < 0.0)
		if n > 50:
			print("world_view: live margin ms p0.1 %.2f p1 %.2f p50 %.2f max %.2f, past the newest frame %.2f %% (n %d, game frame %.2f ms, delay %.2f ms)" % [
				v[int(n * 0.001)], v[int(n * 0.01)], v[n / 2], v[n - 1], 100.0 * late / n, n, _frame_dt * 1000.0, _live_delay() * 1000.0])
		_lm_vals = PackedFloat32Array()


# The game at time t (game clock; INF = the newest frame): camera, field of view and each car's move D = A(t) * A(0)^-1,
# blended between the two drawn frames around t.
func _sample(t: float) -> Dictionary:
	# (2026-12-05: FM3Live.sample, the same steps in C++, with our Godot build; FM3_NATIVE=0 or the official exe: the
	# GDScript below. FM3_NATIVE_CHECK=1: both every frame, the largest difference logged every 5 s)
	var nat_ = _fm3_live()
	# (a native build without extrapolation (no extrap_ms()) does not sample while it is on: GDScript does)
	if nat_ != null and not _live_frames.is_empty() and (_extrap_limit() <= 0.0 or nat_.has_method("extrap_ms")):
		var r_: Dictionary = nat_.call("sample", _live_frames, t, _car_lead, _car_inv, _wheel_inv, _car_attached)
		if _ev("FM3_NATIVE_CHECK") == "1":
			_native_check(r_, _sample_gd(t))
		return r_
	return _sample_gd(t)


var _ncheck_max := 0.0
var _ncheck_n := 0
var _ncheck_ms := 0


func _native_check(a: Dictionary, b: Dictionary) -> void:
	var d := (a["cam"] as Transform3D).origin.distance_to((b["cam"] as Transform3D).origin) + absf(float(a["fov"]) - float(b["fov"]))
	for car in b["moves"]:
		var ta = (a["moves"] as Dictionary).get(car)
		d = maxf(d, 1e9 if ta == null else (ta as Transform3D).origin.distance_to((b["moves"][car] as Transform3D).origin))
		if ta != null:
			for c in 3:
				d = maxf(d, ((ta as Transform3D).basis[c] - (b["moves"][car] as Transform3D).basis[c]).length())
	for car in b["wmoves"]:
		var wa = (a["wmoves"] as Dictionary).get(car)
		for k in 4:
			d = maxf(d, 1e9 if wa == null else ((wa[k] as Transform3D).origin.distance_to((b["wmoves"][car][k] as Transform3D).origin)))
	d = maxf(d, 1e9 if (a["moves"] as Dictionary).size() != (b["moves"] as Dictionary).size() else 0.0)
	_ncheck_max = maxf(_ncheck_max, d)
	_ncheck_n += 1
	if Time.get_ticks_msec() - _ncheck_ms > 5000:
		_ncheck_ms = Time.get_ticks_msec()
		print("world_view: native check: %d samples, largest difference C++ vs GDScript %.9f" % [_ncheck_n, _ncheck_max])


# (2026-12-17, LIVE.md "Why not shorter") FM3_LIVE_EXTRAP=<ms>: a moment past the newest frame (the game's steps come
# in bursts) is not held at the newest frame but carried on from the last two frames' motion, for at most that long;
# [k0, k1, alpha > 1] or [] (not past the newest, or off). The tick stream's frames are 2.8 ms apart: over a 10 ms gap
# a car accelerating at 10 m/s2 drifts about 0.5 mm from where the next frame puts it.
var _extrap_ms := -1.0


func _extrap_limit() -> float:
	# (on by default since 2026-12-17 for the tick stream (frames under 5 ms apart): FM3 stamps each step with its own
	# moment (FM3_LIVE_STEPTIME), so 10 ms ahead the extrapolated car is a median 0.4 mm off, p99 1.4-3.3 mm;
	# FM3_LIVE_EXTRAP=0 off)
	if _extrap_ms < 0.0:
		_extrap_ms = float(_ev("FM3_LIVE_EXTRAP")) if _ev("FM3_LIVE_EXTRAP") != "" else 30.0  # (15 before the lead)
	return _extrap_ms if _frame_dt < 0.005 else 0.0


func _extrap(t: float) -> Array:
	_extrap_limit()
	var n := _live_frames.size()
	if _extrap_limit() <= 0.0 or t == INF or n < 2:
		return []
	var t1 := float(_live_frames[n - 1]["t"])
	if t <= t1:
		return []
	# (FM3_LIVE_EXTRAP_SPAN=<frames>, 2026-12-17: the motion carried on is that over the last <span> frames, not the last
	# two's alone: one uneven step no longer sets the direction for the whole stretch past the newest frame)
	if _extrap_span < 1:
		_extrap_span = clampi(int(_ev("FM3_LIVE_EXTRAP_SPAN")) if _ev("FM3_LIVE_EXTRAP_SPAN") != "" else 8, 1, 16)
	var k0 := maxi(n - 1 - _extrap_span, 0)
	var t0 := float(_live_frames[k0]["t"])
	if t1 - t0 <= 0.0 or t1 - t0 > 0.05:
		return []
	return [k0, n - 1, minf((t - t0) / (t1 - t0), 1.0 + _extrap_ms * 0.001 / (t1 - t0))]


var _extrap_span := 0


# (2026-12-20, as fm3_live.cpp move_at: turned about the body's own origin, not the world's)
func _move_at(a0: Transform3D, a1: Transform3D, inv: Transform3D, alpha: float) -> Transform3D:
	var b := (a0.basis * inv.basis).orthonormalized().slerp((a1.basis * inv.basis).orthonormalized(), alpha)
	return Transform3D(b, a0.origin.lerp(a1.origin, alpha) - b * inv.affine_inverse().origin)


func _sample_gd(t: float) -> Dictionary:
	var k1 := _live_frames.size() - 1
	var k0 := k1
	var alpha := 1.0
	if t != INF and _live_frames.size() > 1:
		var i := _live_frames.size() - 1
		while i > 0 and float(_live_frames[i]["t"]) > t:
			i -= 1
		k0 = i
		k1 = mini(i + 1, _live_frames.size() - 1)
		var span := float(_live_frames[k1]["t"]) - float(_live_frames[k0]["t"])
		alpha = clampf((t - float(_live_frames[k0]["t"])) / span, 0.0, 1.0) if span > 0.0 else 1.0
		var xa_ := _extrap(t)
		if xa_.size() == 3:
			k0 = xa_[0]
			k1 = xa_[1]
			alpha = xa_[2]
	var f0: Dictionary = _live_frames[k0]
	var f1: Dictionary = _live_frames[k1]
	# the cars sampled _car_lead seconds later than the camera (--live-car-lead ms)
	var kc0 := k0
	var kc1 := k1
	var alphac := alpha
	if t != INF and _car_lead != 0.0 and _live_frames.size() > 1:
		var tc := t + _car_lead
		var ic := _live_frames.size() - 1
		while ic > 0 and float(_live_frames[ic]["t"]) > tc:
			ic -= 1
		kc0 = ic
		kc1 = mini(ic + 1, _live_frames.size() - 1)
		var spc := float(_live_frames[kc1]["t"]) - float(_live_frames[kc0]["t"])
		alphac = clampf((tc - float(_live_frames[kc0]["t"])) / spc, 0.0, 1.0) if spc > 0.0 else 1.0
		var xc_ := _extrap(tc)
		if xc_.size() == 3:
			kc0 = xc_[0]
			kc1 = xc_[1]
			alphac = xc_[2]
	var moves := {}
	if _car_attached:
		for car in _car_inv:
			var a0 = _car_in_frame(car, kc0)
			var a1 = _car_in_frame(car, kc1)
			if a0 == null or a1 == null:
				continue
			moves[car] = _move_at(a0, a1, _car_inv[car], alphac)
	# Each wheel's move, the same way (spin between two frames stays under half a turn up to ~200 km/h at 60 fps).
	var wmoves := {}
	if _car_attached:
		for car in _wheel_inv:
			var w0 = _wheels_in_frame(car, kc0)
			var w1 = _wheels_in_frame(car, kc1)
			if w0 == null or w1 == null:
				continue
			var ws := []
			for k in 4:
				ws.append(_move_at(w0[k], w1[k], _wheel_inv[car][k], alphac))
			wmoves[car] = ws
	return {"cam": (f0["cam"] as Transform3D).interpolate_with(f1["cam"] as Transform3D, alpha),
		"fov": lerpf(float(f0["fov"]), float(f1["fov"]), alpha), "moves": moves, "wmoves": wmoves}


# A car's four wheel matrices as of frame k (that frame's, or the latest earlier ones).
func _wheels_in_frame(car: int, k: int):
	while k >= 0:
		var w: Dictionary = _live_frames[k]["wheels"]
		if w.has(car):
			return w[car]
		k -= 1
	return null


# A car's matrix as of frame k: that frame's, or the latest earlier one (a car can be missing from a frame).
func _car_in_frame(car: int, k: int):
	while k >= 0:
		var cars: Dictionary = _live_frames[k]["cars"]
		if cars.has(car):
			return cars[car]
		k -= 1
	return null


# The cars' positions for the track shaders' shadow limit (fm3_carshadow.gdshaderinc): their sun shadows count only
# within some metres (full, then faded to zero) of a car, as the game projects each car's shadow near it only.
# FM3_CAR_SHADOW_R=<full>,<zero> (0 = Godot's shadows everywhere, as before).
var _drawn_car_pos := {}  # car -> where it is drawn this frame (body origin, interpolated: _update_live_cars)
var _car_shadow_img: Image = null
var _car_shadow_tex: ImageTexture = null
func _update_car_shadow_tex() -> void:
	# (2026-12-14: as far as the shadow of a car of 1.6 m reaches, at this sun; the game's shadow box is 5.4 m to each side of the car across
	# the light. Until then 2 / 3 m, fitted in November before the track's shadow formula was right: at Laguna Seca's 26 degrees half of each was missing)
	var el_ := clampf(_sun_to.normalized().y, 0.12, 1.0)
	var rr_ := clampf(2.8 + 1.6 * sqrt(1.0 - el_ * el_) / el_, 4.0, 14.0)
	var r := Vector2(rr_, rr_ + 1.0)
	var e := _ev("FM3_CAR_SHADOW_R")
	if e != "":
		var f := e.replace("_", ",").split_floats(",")
		r = Vector2(f[0], f[1] if f.size() > 1 else f[0] * 1.5)
	if r.x <= 0.0:
		RenderingServer.global_shader_parameter_set("fm3_car_k", Vector4(0, 0, 0, 0))
		return
	if _car_shadow_img == null:
		_car_shadow_img = Image.create(32, 1, false, Image.FORMAT_RGBAF)
		_car_shadow_tex = ImageTexture.create_from_image(_car_shadow_img)
		RenderingServer.global_shader_parameter_set("fm3_cars", _car_shadow_tex)
	var n := 0
	# (where the cars are drawn this frame, interpolated: until 2026-11-27 each car's newest packet, ahead of the drawn car
	# by the interpolation delay (about a metre at racing speed, more with stage B's 120 game frames a second), so a moving
	# car's shadow window ran ahead of it and its shadow popped in and out (user report))
	var pos := _drawn_car_pos
	if pos.is_empty():
		for car in _cars:
			pos[car] = car_transform(_cars[car], _live_axes).origin
	for car in pos:
		if n >= 32:
			break
		var o: Vector3 = pos[car]
		_car_shadow_img.set_pixel(n, 0, Color(o.x, o.z, 0.0, 1.0))
		n += 1
	_car_shadow_tex.update(_car_shadow_img)
	# (w 2: the shaders skip the cars' loop where the sun is not shadowed; 1 without, FM3_CSHADOW_TOGGLE)
	RenderingServer.global_shader_parameter_set("fm3_car_k", Vector4(n, r.x, r.y, 1.0 if _cshadow_old else 2.0))
	if _sw != null:
		var cp_ := PackedVector2Array()
		for car in pos:
			if cp_.size() < 32:
				cp_.append(Vector2(pos[car].x, pos[car].z))
		_sw.call("set_cars", cp_, r.x, r.y)


var _fps_log_ms := 0
var _pf_sum := {}  # (FM3_FPS_LOG: microseconds per part of the frame, summed over the log's 5 s)
var _pf_frames := 0
var _fps_log_on := false


func _pf(part: String, t0: int) -> int:
	var t := Time.get_ticks_usec()
	if _fps_log_on:
		_pf_sum[part] = int(_pf_sum.get(part, 0)) + (t - t0)
	return t


const SUNFLARE_SHADER = preload("res://viewer/fm3_sunflare.gdshader")
# (2026-12-04 night) 2 / 2807 and gain 2.5: fitted to the game's halo around the sun in a sun-facing Autopark frame
# (sunlap.ps1 with its camera saved, ours rendered from it): the brightness the glow adds on the buildings below the sun,
# by distance (200-300 / 300-450 / 450-650 / 650-900 px at 2560 x 1440) game 22 / 17 / 12 / 2, this 18 / 23 / 7 / 0.5;
# the sun's own size (1 / 2807, gain 1) gave 1.3 / 0.6 / 0 / 0. FM3_SUNFLARE_SIZE / _GAIN for tests
const SUNFLARE_SIZE := 2.0 / 2807.0
const SUNFLARE_GAIN := 2.5


# The sun glow (fm3_track_export.py 'sunflare_' nodes, 2026-12-03): the quad's own texture on the additive billboard
# shader, aimed at the sun every frame (_process). FM3_SUNFLARE=0 hides it; FM3_SUNFLARE_SIZE (the quad's tangent
# scale per quad unit) and FM3_SUNFLARE_GAIN are tests.
func _setup_sunflare(mi: MeshInstance3D) -> void:
	var src := mi.mesh.surface_get_material(0) as BaseMaterial3D if mi.mesh.get_surface_count() > 0 else null
	if _ev("FM3_SUNFLARE") == "0" or src == null or src.albedo_texture == null:
		print("world_view: sun glow %s hidden (%s)" % [mi.name, "FM3_SUNFLARE=0" if _ev("FM3_SUNFLARE") == "0" else "no texture"])
		mi.visible = false
		return
	print("world_view: sun glow %s, the sun towards %s" % [mi.name, _sun_to])
	var sm := ShaderMaterial.new()
	sm.shader = SUNFLARE_SHADER
	sm.set_shader_parameter("albedo_tex", src.albedo_texture)
	sm.set_shader_parameter("sun_dir", _sun_to)
	sm.set_shader_parameter("size", float(_ev("FM3_SUNFLARE_SIZE")) if _ev("FM3_SUNFLARE_SIZE") != "" else SUNFLARE_SIZE)
	sm.set_shader_parameter("gain", float(_ev("FM3_SUNFLARE_GAIN")) if _ev("FM3_SUNFLARE_GAIN") != "" else SUNFLARE_GAIN)
	sm.set_shader_parameter("vis_frac", _ev("FM3_SUNFLARE_FRAC") == "1")
	if _ev("FM3_SUNFLARE_OCCL") != "":
		sm.set_shader_parameter("occlusion", float(_ev("FM3_SUNFLARE_OCCL")))
	mi.material_override = sm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 16384.0  # (the vertex shader moves it: never frustum-culled by the quad's own box)
	mi.layers = 2  # (not in the live reflection cube)
	_flare_mats.append(sm)
	_flare_sun_set = Vector3.INF  # (a new glow material: sun_dir set again)
	_flare_nodes.append(mi)


var _view_in_car_said = null  # (the last view kind printed / written to <out>.view)
var _incar_n := 0  # (fps log: frames in-car / all since the last line)
var _incar_all := 0


# FM3_GPU_PROFILE=1 (2026-12-15; FM3_PROFILE is the game's settings profile): Godot's own per-pass GPU timestamps (FM3Live.profile, our build), summed by name over each frame
# (the screens' passes add up), averaged over 5 s, in-car and outside apart; the heaviest 14 printed
var _prof_on := _ev("FM3_GPU_PROFILE") == "1"
var _prof_sum := {}
var _prof_n := {}
var _prof_t := 0


func _prof_tick() -> void:
	var fl = _fm3_live()
	if fl == null or not fl.has_method("profile"):
		_prof_on = false
		return
	if _prof_t == 0:
		if not _merge_in_car and _bench == 0:
			return  # (from the first in-car frame; offline --bench: at once)
		fl.call("profile_enable", true)
		_prof_t = Time.get_ticks_msec()
		return
	var tag := ("in" if _merge_in_car else "out") + (" mode %d" % _gpu_mode if _ev("FM3_GPU_TOGGLE") == "1" else "")
	if _ev("FM3_SCALE_TOGGLE") == "1":
		tag += " scale %d" % _scale_mode
	var ab_ := "FM3_STATIC_ORDER" if _ev("FM3_ORDER_TOGGLE") == "1" else _ev("FM3_AB_TOGGLE")
	if _ev("FM3_AB_CYCLE") != "":
		ab_ = _ev("FM3_AB_CYCLE").get_slice(":", 0)
	if ab_ != "":
		tag += " %s=%s" % [ab_, OS.get_environment(ab_)]
	var fr := {}
	var areas: Array = fl.call("profile")
	# (the areas are times since the frame began: a pass's own time is the next area's start minus its own)
	for i in range(areas.size() - 1):
		var nm := String(areas[i][0])
		fr[nm] = float(fr.get(nm, 0.0)) + float(areas[i + 1][1]) - float(areas[i][1])
	if not _prof_sum.has(tag):
		_prof_sum[tag] = {}
		_prof_n[tag] = 0
	_prof_n[tag] += 1
	for k in fr:
		_prof_sum[tag][k] = float(_prof_sum[tag].get(k, 0.0)) + float(fr[k])
	if Time.get_ticks_msec() - _prof_t > 5000:
		_prof_t = Time.get_ticks_msec()
		# (FM3_AB_TOGGLE=<variable>: a variable the engine reads every 64 frames flipped between 0 and 1 every 5 s, same-race A/B, the
		# profile tagged by it; FM3_ORDER_TOGGLE=1 = FM3_AB_TOGGLE=FM3_STATIC_ORDER)
		var abv_ := "FM3_STATIC_ORDER" if _ev("FM3_ORDER_TOGGLE") == "1" else _ev("FM3_AB_TOGGLE")
		if _ev("FM3_AB_CYCLE") != "":
			# (FM3_AB_CYCLE=<variable>:<n>: the variable stepped through -1 .. n-1, one value every 5 s, the profile tagged by it)
			var cv_ := _ev("FM3_AB_CYCLE").get_slice(":", 0)
			var cn_ := int(_ev("FM3_AB_CYCLE").get_slice(":", 1))
			var cur_ := int(OS.get_environment(cv_)) if OS.get_environment(cv_) != "" else -1
			OS.set_environment(cv_, str(cur_ + 1 if cur_ + 1 < cn_ else -1))
		elif abv_ != "":
			OS.set_environment(abv_, "0" if OS.get_environment(abv_) == "1" else "1")
		for t in _prof_sum:
			var n := float(_prof_n[t])
			var ks: Array = _prof_sum[t].keys()
			ks.sort_custom(func(x, y): return float(_prof_sum[t][x]) > float(_prof_sum[t][y]))
			var tot := 0.0
			for k in ks:
				tot += float(_prof_sum[t][k]) / n
			var parts := []
			for k in ks.slice(0, 14):
				parts.append("%s %.3f" % [k, float(_prof_sum[t][k]) / n])
			print("world_view: gpu profile %s (n %d, %.2f ms): %s" % [t, int(n), tot, " | ".join(parts)])
		_prof_sum = {}
		_prof_n = {}


# FM3_FRAME_LOG=<csv> (2026-12-20, "find the hitches ... why the camera wasn't particularly smooth"): every frame of
# FM3_FRAME_LOG_S seconds (default 40) kept in memory from FM3_FRAME_LOG_AT seconds of race clock on (default 5), written once at
# the end (writing as it goes would make hitches of its own): when the frame began, the script, the draw and the rest of it, the
# clock estimate, the moment shown, the newest step, the camera and the followed car with their axes; and the script's sections of
# the slow frames (<csv>.slow.txt). tools/frame_log.py reads it.
var _fl_path := _ev("FM3_FRAME_LOG")
var _fl := PackedFloat64Array()
var _fl_row := PackedFloat64Array()
var _fl_mount := PackedFloat64Array()  # (<csv>.mount.csv: the game's camera on its car at each step, _own_cam)
var _fl_steps := PackedFloat64Array()  # (<csv>.steps.csv: every step's camera as it came: its time, on our timeline, when read)
var _fl_slow := PackedStringArray()
var _fl_t0 := 0
var _fl_pre := 0
var _fl_post := 0
var _fl_packets := 0
const FL_COLS := 34
# (<csv>.gpu.csv, 2026-12-20 "whats the bottleneck?": where the draw's time goes. Per frame: its start (s), the render setup on the
# processor (ms, RenderingServer.get_frame_setup_time_cpu), the main viewport's render on the processor and on the graphics card (ms),
# the other viewports' (mirrors, cube, ...) summed, the draw calls, objects and primitives of the frame, and how many other viewports are drawing. The
# render times are Godot's own measurements, some frames old on the card: read them as distributions, not frame by frame.)
const FL_GPU_COLS := 10
var _fl_gpu := PackedFloat64Array()
var _fl_gpu_vps: Array = []  # (the SubViewports: a freed one is skipped)


func _fl_gpu_vps_find() -> void:
	_fl_gpu_vps.clear()
	var vp_root := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp_root, true)
	for n in root.find_children("*", "SubViewport", true, false):
		RenderingServer.viewport_set_measure_render_time((n as SubViewport).get_viewport_rid(), true)
		_fl_gpu_vps.append(n)
	# (viewports made later, the mirrors of the cockpit views: as they come, not by searching the scene again)
	node_added.connect(func(n: Node):
		if n is SubViewport:
			RenderingServer.viewport_set_measure_render_time((n as SubViewport).get_viewport_rid(), true)
			_fl_gpu_vps.append(n))


func _fl_gpu_row(tw: int) -> void:
	var vp_root := root.get_viewport_rid()
	var sc := 0.0
	var sg := 0.0
	var nv := 0
	for v in _fl_gpu_vps:
		if is_instance_valid(v) and (v as SubViewport).is_inside_tree() and (v as SubViewport).render_target_update_mode != SubViewport.UPDATE_DISABLED:
			var rid: RID = (v as SubViewport).get_viewport_rid()
			sc += RenderingServer.viewport_get_measured_render_time_cpu(rid)
			sg += RenderingServer.viewport_get_measured_render_time_gpu(rid)
			nv += 1
	_fl_gpu.append_array(PackedFloat64Array([tw / 1e6, RenderingServer.get_frame_setup_time_cpu(),
		RenderingServer.viewport_get_measured_render_time_cpu(vp_root), RenderingServer.viewport_get_measured_render_time_gpu(vp_root), sc, sg,
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME), nv]))


# (the recording written: when its time is up, or when the viewer closes first: a race closed early lost it all, 2026-12-20)
func _fl_write() -> void:
	if _fl_path == "" or _fl_t0 == 0:
		return
	var f := FileAccess.open(_fl_path, FileAccess.WRITE)
	for i in range(0, _fl.size(), FL_COLS):
		var r := PackedStringArray()
		for k in FL_COLS:
			r.append("%.7f" % _fl[i + k])
		f.store_line(",".join(r))
	f.close()
	f = FileAccess.open(_fl_path + ".steps.csv", FileAccess.WRITE)
	for i in range(0, _fl_steps.size(), 16):
		var r := PackedStringArray()
		for k in 16:
			r.append("%.8f" % _fl_steps[i + k])
		f.store_line(",".join(r))
	f.close()
	f = FileAccess.open(_fl_path + ".mount.csv", FileAccess.WRITE)
	for i in range(0, _fl_mount.size(), 19):
		var r := PackedStringArray()
		for k in 19:
			r.append("%.8f" % _fl_mount[i + k])
		f.store_line(",".join(r))
	f.close()
	f = FileAccess.open(_fl_path + ".gpu.csv", FileAccess.WRITE)
	for i in range(0, _fl_gpu.size(), FL_GPU_COLS):
		var r := PackedStringArray()
		for k in FL_GPU_COLS:
			r.append("%.5f" % _fl_gpu[i + k])
		f.store_line(",".join(r))
	f.close()
	f = FileAccess.open(_fl_path + ".slow.txt", FileAccess.WRITE)
	f.store_string("\n".join(_fl_slow) + "\n")
	f.close()
	print("world_view: frame log: %d frames -> %s" % [_fl.size() / FL_COLS, _fl_path])
	_fl_path = ""


func _finalize() -> void:
	_fl_write()


func _fl_begin(tw: int) -> void:
	if _fl_t0 == 0:
		if not _race_running() or _race_clock < (float(_ev("FM3_FRAME_LOG_AT")) if _ev("FM3_FRAME_LOG_AT") != "" else 5.0):
			return
		_fl_t0 = tw
		RenderingServer.frame_pre_draw.connect(func(): _fl_pre = Time.get_ticks_usec())
		RenderingServer.frame_post_draw.connect(func(): _fl_post = Time.get_ticks_usec())
		_fl_gpu_vps_find()
		print("world_view: frame log: recording")
	if tw - _fl_t0 > 1e6 * (float(_ev("FM3_FRAME_LOG_S")) if _ev("FM3_FRAME_LOG_S") != "" else 40.0):
		_fl_write()
		_fl_path = ""
		return
	_fl_row.resize(0)


func _fl_end(tw: int, before: Dictionary) -> void:
	if _fl_row.size() != FL_COLS - 5:
		return
	var te := Time.get_ticks_usec()
	# (the draw's times are the frame before's: its pre / post draw came after its script)
	_fl.append_array(PackedFloat64Array([tw / 1e6, (te - tw) / 1000.0, _fl_pre / 1e6, _fl_post / 1e6, _fl_packets]))
	_fl.append_array(_fl_row)
	_fl_gpu_row(tw)
	if te - tw > 2500:
		var parts := []
		for k in _pf_sum:
			var d := int(_pf_sum[k]) - int(before.get(k, 0))
			if d > 300 and k != "packets_n":
				parts.append("%s %.1f" % [k, d / 1000.0])
		_fl_slow.append("%.6f %.1f ms: %s" % [tw / 1e6, (te - tw) / 1000.0, ", ".join(parts)])


func _process(_delta: float) -> bool:
	var tw0_ := Time.get_ticks_usec()
	if _fl_path != "":
		_fl_begin(tw0_)
	var before_ := _pf_sum.duplicate() if _fps_log_on else {}
	var r_ := _process_frame(_delta)
	_pf("process_all", tw0_)
	if _fl_path != "" and _fl_t0 > 0:
		_fl_end(tw0_, before_)
	if _prof_on:
		_prof_tick()
	if _fps_log_on:
		_incar_all += 1
		_incar_n += int(_merge_in_car)
		# (2026-12-08: a frame whose script took over 30 ms: its steps, and the frame before it in real time)
		var took_ := Time.get_ticks_usec() - tw0_
		if took_ > 30000:
			var parts_ := []
			for k_ in _pf_sum:
				var d_ := int(_pf_sum[k_]) - int(before_.get(k_, 0))
				if d_ > 2000 and k_ != "packets_n":
					parts_.append("%s %d" % [k_, d_ / 1000])
			print("world_view: slow frame: script %d ms (%s)" % [took_ / 1000, ", ".join(parts_)])
		if _ft_samples.size() > 0 and _ft_samples[_ft_samples.size() - 1] > 30.0:
			print("world_view: slow frame: %.0f ms since the last (this frame's script %.1f ms)" % [_ft_samples[_ft_samples.size() - 1], took_ / 1000.0])
	return r_


func _process_frame(_delta: float) -> bool:
	_road_update()
	_frames += 1
	if not _dashes.is_empty():
		_dash_tick()
	_mv_sync()
	_merge_async_poll()  # (the hybrid merge finishing on a worker)
	var tq0_ := Time.get_ticks_usec()
	_pvs_tick()
	tq0_ = _pf("pvs", tq0_)
	_flare_cull()
	_expo_sync()
	_damage_ahead()
	tq0_ = _pf("dmg_ahead", tq0_)
	# (2026-12-05) the game's time for the crowd's animations (fm3_crowd.gdshader fm3_game_time): stops while the game is
	# paused (its race clock standing for 0.3 s), runs otherwise
	if not (_live_port > 0 and _race_clock >= 0.0 and Time.get_ticks_msec() - _race_clock_ms > 300) and _shot_i < 0:
		_game_time += _delta  # ((not during the PVS shots: the crowd's animation would differ between their pictures)
		RenderingServer.global_shader_parameter_set("fm3_game_time", _game_time)
		if _sw != null and _sw_people:
			_sw.call("people_time", _game_time * 30.0)
	if _sun_layers_on and _frames % 120 == 2:
		_sun_layers()  # (cameras made later: each sees one sun)
	_fps_log_on = _ev("FM3_FPS_LOG") == "1"
	if _fps_log_on:
		# (2026-12-08: the real time between process calls (_delta is smoothed by Godot), for their median / p99 / max)
		var now_us_ := Time.get_ticks_usec()
		if _ft_last_us > 0:
			_ft_samples.append((now_us_ - _ft_last_us) / 1000.0)
		_ft_last_us = now_us_
		# (measuring: frames a second, draw calls, primitives and the CPU's process time, every 5 s; FM3_NO_VSYNC=1 with it)
		_wheel_shadow_ab_frame()
		if _frames == 2 and _ev("FM3_NO_VSYNC") == "1":
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		if Time.get_ticks_msec() - _fps_log_ms > 5000:
			_fps_log_ms = Time.get_ticks_msec()
			if _occluders_made > 0 and _ev("FM3_OCC_TOGGLE") == "1":
				# (A/B within one boot, 2026-12-05: boots differ by up to 15 %): the occlusion mode of the 5 s just logged,
				# then the next: 0 off, 1 the window and screens, 2 those and the cube's faces
				print("world_view: fps log: occ mode %d" % _occ_mode)
				_occ_mode = (_occ_mode + 1) % 3
				root.use_occlusion_culling = _occ_mode >= 1
				for scr in _screens:
					(scr["viewport"] as Viewport).use_occlusion_culling = _occ_mode >= 1
				for vp_ in _live_cube_vps:
					(vp_ as Viewport).use_occlusion_culling = _occ_mode == 2
			if _ev("FM3_DRAW_CENSUS") == "1":
				_draw_census()
			if _ev("FM3_WASTE_CENSUS") == "1":
				_waste_census()
			if _ev("FM3_WHEEL_SHADOW_AB") == "1":
				_wheel_shadow_ab_tick()
			if _ev("FM3_HYB_TOGGLE") == "1" and _merge_done and _merge_setting() == "2":
				# (same-boot A/B of the hybrid, 2026-12-06: 1 the cube draws the merged meshes, 0 their sources as without it)
				print("world_view: fps log: hyb mode %d" % _hyb_mode)
				_hyb_mode = 1 - _hyb_mode
				for s_ in _merge_sources:
					if is_instance_valid(s_) and (s_ as Node).has_meta("fm3_merge_layers"):
						var ol_ := int((s_ as Node).get_meta("fm3_merge_layers"))
						(s_ as VisualInstance3D).layers = ((ol_ & ~1) | CUBE_SKIP_LAYER) if _hyb_mode == 1 else ol_
				for m_ in _merge_nodes:
					if is_instance_valid(m_):
						(m_ as Node3D).visible = _hyb_mode == 1
			if _ev("FM3_TICK_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-06: the game's camera and cars from its logic thread at 360 Hz (1) or from its drawn
				# frames (0): FM3's live_camera.cpp reads FM3_LIVE_TICK from this process's environment)
				if _tick_mode < 0:
					_tick_mode = 0 if OS.get_environment("FM3_LIVE_TICK") == "0" else 1
				print("world_view: fps log: tick mode %d" % _tick_mode)
				_tick_mode = 1 - _tick_mode
				OS.set_environment("FM3_LIVE_TICK", str(_tick_mode))
			if _ev("FM3_WSKIN_TOGGLE") == "1" and not _wskins.is_empty():
				# (same-boot A/B, 2026-12-07: the wheels as one skinned mesh per car (1) or their separate parts (0))
				print("world_view: fps log: wskin mode %d (%d cars)" % [0 if _wskin_off else 1, _wskins.size()])
				# (paused: a picture before the switch and two after, the stream standing still: the wheels compared)
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_screens_picture().save_png(_wsab_path("wskin_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_wheel_skins_enable(_wskin_off)
			if _ev("FM3_CUBELITE_TOGGLE") == "1" and _merge_done:
				print("world_view: fps log: cubelite mode %d" % (1 if _cubelite_on else 0))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "cubelite"
					_screens_picture().save_png(_wsab_path("cubelite_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_cubelite_on = not _cubelite_on
				_cubelite_apply()
			if _ev("FM3_SPLITS_TOGGLE") == "1" and _shadow_sun != null:
				# (same-boot A/B, 2026-12-09: the sun's shadow in 4 cascades (0) or 2 (1): each cascade draws the casters again;
				# paused: paired pictures)
				var two_ := _shadow_sun.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
				print("world_view: fps log: splits mode %d" % (1 if two_ else 0))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "splits"
					_screens_picture().save_png(_wsab_path("splits_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_shadow_sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS if two_ else DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			if _ev("FM3_TODAY2_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-09: the day's changes together (1) or off (0): back-face culling and car shadows
				# where the game has them, the blend recipes as constants, the exposure view at 20 Hz)
				var td_ := _track_cull_on
				print("world_view: fps log: today2 mode %d" % (1 if td_ else 0))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "today2"
					_screens_picture().save_png(_wsab_path("today2_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_track_cull_on = not td_
				_track_nosh_on = not td_
				_track_modeconst_on = not td_
				EXPO_HZ = 0.0 if td_ else 20.0
				_track_variants_commit()
			if _ev("FM3_STATIC_TOGGLE") == "1" and _sw != null:
				print("world_view: fps log: static mode %d" % int(_sw_on))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "static"
					_screens_picture().save_png(_wsab_path("static_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_static_set(not _sw_on)
			if _ev("FM3_STATIC_OCCL_TOGGLE") == "1" and _sw != null:
				var oc_: bool = _sw.call("get_occlusion")
				print("world_view: fps log: occl mode %d" % int(oc_))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "occl"
					_screens_picture().save_png(_wsab_path("occl_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_sw.call("set_occlusion", not oc_)
			if _ev("FM3_ORDER_TOGGLE") == "1":
				print("world_view: fps log: order mode %d" % int(_track_order))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "order"
					_screens_picture().save_png(_wsab_path("order_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_track_order = not _track_order
				_track_order_apply()
			if _ev("FM3_RES_TOGGLE") == "1" and not _screens.is_empty():
				# (same-boot test of what bounds the triple, 2026-12-12: the screens' 3D at full resolution (0) or a quarter
				# of each side (1): the CPU's work is the same, the GPU's pixels 1/16)
				var lo_: bool = (_screens[0]["viewport"] as Viewport).scaling_3d_scale < 0.9
				print("world_view: fps log: res mode %d" % int(lo_))
				for scr in _screens:
					(scr["viewport"] as Viewport).scaling_3d_scale = 1.0 if lo_ else 0.25
			if _ev("FM3_FS_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-10: the window (0), Godot's fullscreen (1: borderless, one pixel larger than the
				# screen so the driver keeps compositing) and exclusive fullscreen (2: exactly the screen, so the driver
				# may flip it directly, without the compositor), cycled every 5 s; the line names the period that ended)
				var fsm_: int = {DisplayServer.WINDOW_MODE_WINDOWED: 0, DisplayServer.WINDOW_MODE_FULLSCREEN: 1,
					DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN: 2}.get(DisplayServer.window_get_mode(), 0)
				print("world_view: fps log: fs mode %d (window %s at %s)" % [fsm_, str(DisplayServer.window_get_size()), str(DisplayServer.window_get_position())])
				var nx_: int = (fsm_ + 1) % 3
				if nx_ == 0:
					DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
					DisplayServer.window_set_size(root.size)
				else:
					DisplayServer.window_set_mode([0, DisplayServer.WINDOW_MODE_FULLSCREEN, DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN][nx_])
			if _ev("FM3_LOD_TOGGLE") == "1" and not _lod_nodes.is_empty():
				# (same-boot A/B, 2026-12-09 night: FM3's levels of detail by distance (1) or the near model everywhere (0);
				# paired paused pictures as the others)
				print("world_view: fps log: lod mode %d" % _lod_mode)
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "lod"
					_screens_picture().save_png(_wsab_path("lod_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_lod_mode = 1 - _lod_mode
				_lod_apply()
			if _ev("FM3_EXPOHZ_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-09: the exposure view at most 20 times a second (1) or every 10 frames (0))
				print("world_view: fps log: expohz mode %d" % (1 if EXPO_HZ > 0.0 else 0))
				EXPO_HZ = 0.0 if EXPO_HZ > 0.0 else 20.0
			if _ev("FM3_EXPOOFF_TOGGLE") == "1":
				# (same-boot measurement, 2026-12-09: the exposure view every 10 frames (0) or not at all (1): its share)
				print("world_view: fps log: expooff mode %d" % (1 if EXPO_EVERY > 1000 else 0))
				EXPO_EVERY = 10 if EXPO_EVERY > 1000 else 1000000
			if _ev("FM3_CUBESTEP_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-09: the cube by distance (1) or by refresh rate (0); its paired pictures are taken
				# paused, where both are the same)
				var cs_on_ := _cubestep_mode == 1
				print("world_view: fps log: cubestep mode %d" % (1 if cs_on_ else 0))
				_cubestep_mode = 0 if cs_on_ else 1
				_cube_step_at = Vector3(INF, INF, INF)
				_cube_step_left = 0
			if _ev("FM3_CUBEOFF_TOGGLE") == "1":
				# (same-boot measurement, 2026-12-09: the live cube's faces drawn (0) or none (1): its whole cost, the most
				# baked probes could save)
				print("world_view: fps log: cubeoff mode %d" % _cubeoff_mode)
				_cubeoff_mode = 1 - _cubeoff_mode
			if _ev("FM3_CUBEHZ_TOGGLE") == "1":
				# (same-boot measurement, 2026-12-06: the live cube at its refresh (0) or half of it (1): its CPU share)
				print("world_view: fps log: cubehz mode %d" % _cubehz_mode)
				_cubehz_mode = 1 - _cubehz_mode
			if _ev("FM3_MAXPERF_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-06: the options that change the picture or the stream together: the screens at MSAA 2x
				# and the game's race cap at 30 (1), or as set (0))
				print("world_view: fps log: maxperf mode %d" % _maxperf_mode)
				_maxperf_mode = 1 - _maxperf_mode
				if _gpu_msaa0 < 0:
					_gpu_msaa0 = int((_screens[0]["viewport"] as Viewport).msaa_3d) if not _screens.is_empty() else int(root.msaa_3d)
				if _ev("FM3_MAXPERF_MSAA") != "0":
					for scr in _screens:
						(scr["viewport"] as Viewport).msaa_3d = Viewport.MSAA_2X if _maxperf_mode == 1 else _gpu_msaa0
				if _ev("FM3_MAXPERF_CAP") != "0":
					OS.set_environment("FM3_STAGE_B_FPS", "30" if _maxperf_mode == 1 else "60")
			if _ev("FM3_GPU_TOGGLE") == "1":
				# (diagnostic same-boot A/B, 2026-12-06: what the GPU-bound frame pays for; the mode of the 5 s just logged,
				# then the next: 0 as set, 1 the screens at MSAA 2x, 2 MSAA off, 3 the suns' shadows off)
				print("world_view: fps log: gpu mode %d" % _gpu_mode)
				_gpu_mode = (_gpu_mode + 1) % 4
				if _gpu_msaa0 < 0:
					_gpu_msaa0 = int((_screens[0]["viewport"] as Viewport).msaa_3d) if not _screens.is_empty() else int(root.msaa_3d)
				var ms_: int = [_gpu_msaa0, Viewport.MSAA_2X, Viewport.MSAA_DISABLED, _gpu_msaa0][_gpu_mode]
				for scr in _screens:
					(scr["viewport"] as Viewport).msaa_3d = ms_
				if _screens.is_empty():
					root.msaa_3d = ms_
				for l_ in root.find_children("*", "DirectionalLight3D", true, false):
					var dl_ := l_ as DirectionalLight3D
					if not dl_.has_meta("fm3_gpu_shadow"):
						dl_.set_meta("fm3_gpu_shadow", dl_.shadow_enabled)
					dl_.shadow_enabled = bool(dl_.get_meta("fm3_gpu_shadow")) and _gpu_mode != 3
			if _ev("FM3_SCALE_TOGGLE") == "1":
				# (diagnostic same-boot A/B, 2026-12-06: the screens' 3D at half resolution (1) or full (0): how GPU-bound the
				# frame is)
				print("world_view: fps log: scale mode %d" % _scale_mode)
				_scale_mode = 1 - _scale_mode
				for scr in _screens:
					(scr["viewport"] as Viewport).scaling_3d_scale = 0.5 if _scale_mode == 1 else 1.0
				if _screens.is_empty():
					root.scaling_3d_scale = 0.5 if _scale_mode == 1 else 1.0
			if _ev("FM3_PRESENT_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-06: the game's own window presented (0) or left out (1) in the one-window stage B,
				# FM3's stage_b.cpp reading FM3_SKIP_PRESENT from this process's environment)
				print("world_view: fps log: skip mode %d" % _skip_mode)
				_skip_mode = 1 - _skip_mode
				OS.set_environment("FM3_SKIP_PRESENT", str(_skip_mode))
			if _ev("FM3_SBFPS_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-06: the game's own race frame cap, 120 (mode 0) or 30 (1; FM3_SBFPS_LOW), in this process's
				# environment: FM3's stage_b.cpp reads it 4 times a second and applies a change at once. How much the game's
				# own frame (its simulation, HUD, post-processing) costs the viewer)
				print("world_view: fps log: sbfps mode %d" % _sbfps_mode)
				_sbfps_mode = 1 - _sbfps_mode
				OS.set_environment("FM3_STAGE_B_FPS", (_ev("FM3_SBFPS_LOW") if _ev("FM3_SBFPS_LOW") != "" else "30") if _sbfps_mode == 1 else (_ev("FM3_SBFPS_HIGH") if _ev("FM3_SBFPS_HIGH") != "" else "60"))
			if _ev("FM3_PVS_TOGGLE") == "1" and not _pvs.is_empty():
				# (same-boot A/B, 2026-12-06: the game's visibility cells hide the track's nodes (1) or not (0))
				print("world_view: fps log: pvs mode %d (cell %d, %d hidden; %s)" % [1 if _pvs_on else 0, _pvs_cell, _pvs_hidden.size(), _pvs_dbg])
				_pvs_on = not _pvs_on
			if _ev("FM3_DRAWSKIP_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: FM3 leaving out the game's unused draws while the race runs (1) or drawing them (0);
				# FM3's stage_b.cpp reads FM3_DRAWS_SKIP from this process's environment 4 times a second)
				var dsk_ := OS.get_environment("FM3_DRAWS_SKIP") != "0"
				print("world_view: fps log: drawskip mode %d (unused %s)" % [1 if dsk_ else 0, str(_game_draws_unused)])
				OS.set_environment("FM3_DRAWS_SKIP", "0" if dsk_ else "1")
			if _ev("FM3_GPUATTR_TOGGLE") == "1":
				_gpuattr_tick()
			if _ev("FM3_TODAY_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: the day's lossless changes together, on (1) or off (0): the game's draws left out,
				# the PVS out of the culling tree, the AI bodies merged, faded wheel parts shadows-only)
				print("world_view: fps log: today mode %d" % (1 if _today_on else 0))
				_today_on = not _today_on
				OS.set_environment("FM3_DRAWS_SKIP", "1" if _today_on else "0")
				OS.set_environment("FM3_FADE_HIDE", "1" if _today_on else "0")
				if _pvs_vis != _today_on and not _pvs.is_empty():
					_pvs_vis = _today_on
					for mi_ in _pvs_hidden:
						_pvs_show(mi_)
					_pvs_hidden = []
					_pvs_cell = -3
				_body_merge_swap(not _today_on)  # (the merges swapped, not rebuilt: no rebuild hitch in the periods)
				_cshadow_old = not _today_on
			if _ev("FM3_MIRRORMERGE_TOGGLE") == "1":
				print("world_view: fps log: mirrormerge mode %d" % (1 if _mirror_merged else 0))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "mmerge"
					_screens_picture().save_png(_wsab_path("mmerge_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_mirror_merged = not _mirror_merged
				_mirror_mask_apply()
			if _ev("FM3_MERGEPVS_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-08: the merged meshes hidden by the PVS with their sources (1) or always drawn (0);
				# paused: paired pictures)
				print("world_view: fps log: mergepvs mode %d (%d cells with merged meshes)" % [1 if _merge_pvs_on else 0, _merge_pvs.size()])
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "mpvs"
					_screens_picture().save_png(_wsab_path("mpvs_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_merge_pvs_on = not _merge_pvs_on
				_pvs_cell = -3
			if _ev("FM3_HUDHZ_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-08: the HUD every frame (0) or at most 60 times a second (1))
				print("world_view: fps log: hudhz mode %d" % (1 if _hud_hz_override == 60 else 0))
				_hud_hz_override = 0 if _hud_hz_override == 60 else 60
			if _ev("FM3_MODECONST_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-09: the fm3_blend family's recipe a constant per material (1) or the uniform (0))
				print("world_view: fps log: modeconst mode %d" % (1 if _track_modeconst_on else 0))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "modeconst"
					_screens_picture().save_png(_wsab_path("modeconst_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_track_modeconst_on = not _track_modeconst_on
				_track_variants_commit()
			if _ev("FM3_TRACKCULL2_TOGGLE") == "1" or _ev("FM3_CSHADOW2_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-09: the one-sided materials culled (1) or two-sided (0); the materials the game draws
				# no car shadow on without (1) or with (0) the sun's shadow; paused: paired pictures)
				var tg_ := "trackcull2" if _ev("FM3_TRACKCULL2_TOGGLE") == "1" else "cshadow2"
				var on_ := _track_cull_on if tg_ == "trackcull2" else _track_nosh_on
				print("world_view: fps log: %s mode %d (%d materials)" % [tg_, 1 if on_ else 0, _track_vmats.size()])
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = tg_
					_screens_picture().save_png(_wsab_path("%s_%d_a" % [tg_, _wsk_shots]))
					_wsk_frame = _frames
				if tg_ == "trackcull2":
					_track_cull_on = not _track_cull_on
				else:
					_track_nosh_on = not _track_nosh_on
				_track_variants_commit()
			if _ev("FM3_TRACKCULL_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-09: the track shaders drawn two-sided as today (0) or with back faces culled (1), an
				# upper bound of research item 10 (FM3's own cull state per material is not read yet); the shaders are compiled
				# again; paused: paired pictures show the faces that go missing)
				var tc_on_ := _tcull_on
				_tcull_on = not _tcull_on
				print("world_view: fps log: trackcull mode %d (code says %s)" % [1 if tc_on_ else 0, str((BAKED_SHADER as Shader).code.contains("render_mode cull_back"))])
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "tcull"
					_screens_picture().save_png(_wsab_path("tcull_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				for sh_ in [BAKED_SHADER, BAKED_CUT_SHADER, BAKED_ARRAY1_SHADER, BAKED_ARRAY1_CUT_SHADER, BAKED_BLEND_SHADER, BLEND_SHADER, BLEND_ALPHA_SHADER]:
					var c_ := (sh_ as Shader).code
					(sh_ as Shader).code = c_.replace("render_mode cull_back", "render_mode cull_disabled") if tc_on_ else c_.replace("render_mode cull_disabled", "render_mode cull_back")
			if _ev("FM3_MIRRORHZ_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-08: the in-car mirror's view every frame (0) or at most 60 times a second (1))
				print("world_view: fps log: mirrorhz mode %d" % (1 if _mirror_hz_override == 60 else 0))
				_mirror_hz_override = 0 if _mirror_hz_override == 60 else 60
			if _ev("FM3_A2C_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: the cut-outs (fm3_baked_cut, its array variant) drawn opaque with hardware alpha to
				# coverage (1, our build's FM3_GD_A2C_OPAQUE) or blended in the transparent pass (0): the engine reads the switch
				# when a shader compiles, so the two shaders are compiled again; paused: paired pictures)
				var a2c_ := OS.get_environment("FM3_GD_A2C_OPAQUE") == "1"
				print("world_view: fps log: a2c mode %d" % (1 if a2c_ else 0))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "a2c"
					_screens_picture().save_png(_wsab_path("a2c_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				OS.set_environment("FM3_GD_A2C_OPAQUE", "0" if a2c_ else "1")
				for sh_ in [BAKED_CUT_SHADER, BAKED_ARRAY1_CUT_SHADER]:
					(sh_ as Shader).code = (sh_ as Shader).code  # (Shader.set_code preprocesses the includes and compiles again)
			if _ev("FM3_CSHADOW_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: the track shaders' car-shadow loop skipped where the sun is not shadowed (1) or not (0))
				print("world_view: fps log: cshadow mode %d" % (0 if _cshadow_old else 1))
				_cshadow_old = not _cshadow_old
			if _ev("FM3_FADEHIDE_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: fully faded wheel blur parts left out (1) or drawn at transparency 1 (0); our build's
				# FM3Live.place reads FM3_FADE_HIDE every 64 calls)
				var fh_ := OS.get_environment("FM3_FADE_HIDE") != "0"
				print("world_view: fps log: fadehide mode %d" % (1 if fh_ else 0))
				OS.set_environment("FM3_FADE_HIDE", "0" if fh_ else "1")
			if _ev("FM3_SPROXY_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: the merged cars' shadows through one proxy per group (1) or every surface (0); paused:
				# paired pictures)
				print("world_view: fps log: sproxy mode %d" % (1 if _sproxy_on else 0))
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "sproxy"
					_screens_picture().save_png(_wsab_path("sproxy_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_sproxy_on = not _sproxy_on
				for car in _bmerge.keys():
					_body_merge_free(car)
				_body_merge_update(true)
			if _ev("FM3_SHADOWOFF_TOGGLE") == "1":
				# (diagnostic same-boot A/B, 2026-12-07: what the sun's shadows cost, CPU and GPU: off (1) or on (0); changes the
				# picture)
				var dls_ := root.find_children("*", "DirectionalLight3D", true, false)
				if _shadowoff_lights.is_empty():
					for l_ in dls_:
						if (l_ as DirectionalLight3D).shadow_enabled:
							_shadowoff_lights.append(l_)
				print("world_view: fps log: shadowoff mode %d" % (1 if _shadowoff else 0))
				_shadowoff = not _shadowoff
				for l_ in _shadowoff_lights:
					(l_ as DirectionalLight3D).shadow_enabled = not _shadowoff
			if _ev("FM3_PMERGE_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: the player's car merged outside the in-car view (1) or its parts (0); paused: paired
				# pictures)
				print("world_view: fps log: pmerge mode %d (player merged %s)" % [1 if _player_merge_on else 0, str(_bmerge.has(_live_player))])
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "pmerge"
					_screens_picture().save_png(_wsab_path("pmerge_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_player_merge_on = not _player_merge_on
				if not _player_merge_on:
					_body_merge_free(_live_player)
				else:
					_body_merge_update(true)
			if _ev("FM3_WMERGE_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: the AI cars' wheels merged per wheel (1) or their parts (0), the bodies merged either
				# way; paused: paired pictures as for the body merge)
				print("world_view: fps log: wmerge mode %d (%d cars merged)" % [1 if _wheel_merge_on else 0, _bmerge.size()])
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "wmerge"
					_screens_picture().save_png(_wsab_path("wmerge_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				_wheel_merge_on = not _wheel_merge_on
				for car in _bmerge.keys():
					_body_merge_free(car)
				_body_merge_update(true)
			if _ev("FM3_BMERGE_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: the AI cars' bodies merged (1) or their parts (0))
				print("world_view: fps log: bmerge mode %d (%d cars merged)" % [0 if _bmerge_swapped else 1, _bmerge.size()])
				if _race_started and not _race_running() and _wsk_shots < 2 and _wsk_frame < 0:
					_ab_tag = "bmerge"
					_screens_picture().save_png(_wsab_path("bmerge_%d_a" % _wsk_shots))
					_wsk_frame = _frames
				# (2026-12-07: swapped, not rebuilt: the merged meshes kept, the parts' meshes back and the instances hidden, or
				# the other way; a rebuild of every car at each switch put ~0.5 s of slow frames into the merged periods)
				_body_merge_swap(not _bmerge_swapped)
			if _ev("FM3_CARHIDE_TOGGLE") == "1" and _race_started:
				# (diagnostic same-boot A/B, 2026-12-07: what the AI cars cost: hidden (1) or drawn (0); changes the picture)
				print("world_view: fps log: carhide mode %d" % (1 if _carhide else 0))
				_carhide = not _carhide
				_wsk_diag_hide = _carhide
				for car in _wskins:
					for g in _wskins[car]["groups"]:
						g["state"] = []
						if _carhide:
							RenderingServer.instance_set_visible(g["inst"], false)
				for part in _car_parts:
					var gi_ = part[0]
					if not is_instance_valid(gi_) or int(part[1]) == _live_player:
						continue
					RenderingServer.instance_set_visible((gi_ as GeometryInstance3D).get_instance(), false if _carhide else (gi_ as GeometryInstance3D).is_visible_in_tree())
			if _ev("FM3_PTHREAD_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-07: our Godot build's Vulkan present on a thread of its own (1) or on the
				# rendering thread (0); the driver reads FM3_GD_PRESENT_THREAD from this process's environment every 64 frames)
				var pt_ := OS.get_environment("FM3_GD_PRESENT_THREAD") == "1"
				print("world_view: fps log: pthread mode %d" % (1 if pt_ else 0))
				OS.set_environment("FM3_GD_PRESENT_THREAD", "0" if pt_ else "1")
			if _ev("FM3_PVSVIS_TOGGLE") == "1" and not _pvs.is_empty():
				# (same-boot A/B, 2026-12-07: the cells' hidden nodes out of the culling tree (1) or masked by layer (0))
				print("world_view: fps log: pvsvis mode %d (%d hidden)" % [1 if _pvs_vis else 0, _pvs_hidden.size()])
				_pvs_vis = not _pvs_vis
				for mi_ in _pvs_hidden:
					_pvs_show(mi_)
				_pvs_hidden = []
				_pvs_cell = -3
			if _ev("FM3_MV_TOGGLE") == "1" and _mv_vp != null:
				# (same-boot A/B, 2026-12-06: the triple screens as one multiview render (1) or three viewports (0))
				print("world_view: fps log: mv mode %d" % (1 if _mv_on else 0))
				_mv_set(not _mv_on)
			if _ev("FM3_PLACE_TOGGLE") == "1" and _fm3_live() != null and _fm3_live().has_method("set_direct"):
				# (same-boot A/B, 2026-12-06: the plain car parts' transforms straight to the RenderingServer (1) or through
				# their nodes (0))
				var nl_ = _fm3_live()
				print("world_view: fps log: place mode %d" % (1 if nl_.call("get_direct") else 0))
				nl_.call("set_direct", not nl_.call("get_direct"))
			if _ev("FM3_VSYNC_TOGGLE") == "1":
				# (same-boot A/B, 2026-12-06: Tracy's live _execute_frame (submit / present) is 1.6 ms a frame against 0.66
				# offline: the present mode of the 5 s just logged, then the next: 0 vsync on, 1 off, 2 mailbox)
				print("world_view: fps log: vsync mode %d (%d)" % [_vs_mode, DisplayServer.window_get_vsync_mode()])
				_vs_mode = (_vs_mode + 1) % 3
				DisplayServer.window_set_vsync_mode([DisplayServer.VSYNC_ENABLED, DisplayServer.VSYNC_DISABLED, DisplayServer.VSYNC_MAILBOX][_vs_mode])
			if _ev("FM3_MERGE_TOGGLE") == "1" and _merge_done and _merge_setting() == "1":
				# (same-boot A/B of the full merge, 2026-12-05: the merged meshes or their sources, flipped every 5 s)
				print("world_view: fps log: merge mode %d" % _merge_mode)
				_merge_mode = 1 - _merge_mode
				for m_ in _merge_nodes:
					if is_instance_valid(m_):
						(m_ as Node3D).visible = _merge_mode == 1
				for s_ in _merge_sources:
					if is_instance_valid(s_):
						(s_ as Node3D).visible = _merge_mode == 0
			if _ft_samples.size() > 10:
				var fs_ := _ft_samples.duplicate()
				fs_.sort()
				var drawn_ := Engine.get_frames_drawn() - _ft_drawn0
				print("world_view: fps log: frame ms median %.2f p99 %.2f max %.2f (%d process calls, %d frames drawn)" % [fs_[fs_.size() / 2], fs_[int(fs_.size() * 0.99)], fs_[fs_.size() - 1], fs_.size(), drawn_])
			_ft_drawn0 = Engine.get_frames_drawn()
			_ft_samples = PackedFloat32Array()
			# (2026-12-08: the share of frames in-car: the tests' in-car switch lands at different times, and chase and
			# cockpit differ by ~40 % in fps)
			print("world_view: fps log: %.1f fps, %d draw calls, %.2f M primitives, process %.2f ms, in-car %d%%" % [Engine.get_frames_per_second(),
				RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
				RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 1e6,
				Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, 100 * _incar_n / maxi(_incar_all, 1)])
			_incar_n = 0
			_incar_all = 0
			# (draw calls by pass: the main view's objects / its shadows, and the live cube's viewports together)
			var vpm: Viewport = root
			var cube_v := 0
			var cube_s := 0
			for cc in _live_cube_cams:
				var cvp := (cc as Node).get_viewport() if cc is Node else null
				if cvp != null and cvp != vpm:
					cube_v += cvp.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)
					cube_s += cvp.get_render_info(Viewport.RENDER_INFO_TYPE_SHADOW, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)
			# (2026-12-05: the faces not drawn this frame report their last count, so the six summed are the whole cube;
			# a frame draws _live_cube_faces of them: "a frame" scales by that. The triple screens are viewports of
			# their own (the root draws no 3D then): counted apart.)
			var scr_v := 0
			var scr_s := 0
			for scr in _screens:
				var svp := (scr["camera"] as Node).get_viewport()
				if svp != null and svp != vpm:
					scr_v += svp.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)
					scr_s += svp.get_render_info(Viewport.RENDER_INFO_TYPE_SHADOW, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)
			var cube_f := float(mini(_live_cube_faces, 6)) / 6.0
			print("world_view: fps log: draw calls: main %d + shadows %d, screens %d + shadows %d, cube (6 faces) %d + shadows %d, a frame ~%d; objects in view %d" % [
				vpm.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME),
				vpm.get_render_info(Viewport.RENDER_INFO_TYPE_SHADOW, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME), scr_v, scr_s,
				cube_v, cube_s, int(cube_v * cube_f),
				vpm.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE, Viewport.RENDER_INFO_OBJECTS_IN_FRAME)])
			if _hud != null and "draw_us" in _hud:
				_pf_sum["hud_draw"] = int(_hud.draw_us)
				_hud.draw_us = 0
			var parts := []
			for k in _pf_sum:
				parts.append("%s %.2f" % [k, float(_pf_sum[k]) / 1000.0 / maxi(_pf_frames, 1)])
			print("world_view: fps log: ms a frame: " + ", ".join(parts))
			# (2026-11-30, RENDERER-OPTIMIZATION.md 9: CPU and GPU time of the main view and the cube faces, and the frame's
			# setup on the CPU: which side bounds us)
			var rs_ := RenderingServer
			var cpu_c := 0.0
			var gpu_c := 0.0
			for cc in _live_cube_cams:
				var cvp2 := (cc as Node).get_viewport() if cc is Node else null
				if cvp2 != null and cvp2 != vpm:
					rs_.viewport_set_measure_render_time(cvp2.get_viewport_rid(), true)
					cpu_c += rs_.viewport_get_measured_render_time_cpu(cvp2.get_viewport_rid())
					gpu_c += rs_.viewport_get_measured_render_time_gpu(cvp2.get_viewport_rid())
			rs_.viewport_set_measure_render_time(vpm.get_viewport_rid(), true)
			print("world_view: fps log: render ms: main cpu %.2f gpu %.2f, cube faces cpu %.2f gpu %.2f, frame setup cpu %.2f" % [
				rs_.viewport_get_measured_render_time_cpu(vpm.get_viewport_rid()), rs_.viewport_get_measured_render_time_gpu(vpm.get_viewport_rid()),
				cpu_c, gpu_c, rs_.get_frame_setup_time_cpu()])
			# (2026-12-12: the triple screens' own times, never logged before)
			var cpu_s := 0.0
			var gpu_s := 0.0
			for scr in _screens:
				var sr_: RID = (scr["viewport"] as Viewport).get_viewport_rid()
				rs_.viewport_set_measure_render_time(sr_, true)
				cpu_s += rs_.viewport_get_measured_render_time_cpu(sr_)
				gpu_s += rs_.viewport_get_measured_render_time_gpu(sr_)
			if not _screens.is_empty():
				print("world_view: fps log: screens ms: cpu %.2f gpu %.2f" % [cpu_s, gpu_s])
			_pf_sum.clear()
			_pf_frames = 0
		_pf_frames += 1
	if _frames == 3:
		_crowd3d()
	_game_draws_update()
	var tp_ := Time.get_ticks_usec()
	_water_step(_delta)
	_crowd3d_update()
	tp_ = _pf("crowd", tp_)
	_exposure_update()
	tp_ = _pf("exposure", tp_)
	_game_feed_update()
	tp_ = _pf("feed", tp_)
	_fog_update()
	tp_ = _pf("fog", tp_)
	# the sky dome stays centred on the camera, as FM3 draws it (fm3_track_export.py: skydome_ nodes)
	if _cam != null and _cam.is_inside_tree():
		for sk in _sky_nodes:
			(sk as Node3D).global_position = _cam.global_position + Vector3(0, _sky_dy, 0)
		if _sun_to != _flare_sun_set:  # (2026-12-07: when it changes; a material set re-uploads its uniforms)
			_flare_sun_set = _sun_to
			for fm in _flare_mats:
				(fm as ShaderMaterial).set_shader_parameter("sun_dir", _sun_to)
	if _live_port > 0 and _frames > 3:
		tp_ = Time.get_ticks_usec()
		_live_step()
		tp_ = _pf("live_step", tp_)
		_update_car_shadow_tex()
		_pf("car_shadow_tex", tp_)
		return false
	if _frames > 3 and (_frames & 7) == 4:
		_beyond_update()
	if _fly and _frames > 3:
		if _frames == 4:
			_fly_xf = _cam.global_transform
			var fwd := -_fly_xf.basis.z
			_yaw = atan2(-fwd.x, -fwd.z)
			_pitch = asin(clamp(fwd.y, -1.0, 1.0))
			print("world_view: free-fly mode (WASD, Q/E, right mouse to look, Shift/Ctrl speed, Esc quits)")
		_fly_step(_delta)
		return false
	if _frames == 3 and _ev("FM3_GD_PRESENT_THREAD") == "":
		# (2026-12-12: the triple's present on a thread of its own, our Godot build: +3.6 % now that the CPU's wait in the present
		# counts; 2026-12-20, one screen too: the main thread limits there (the card 47 % busy) and waited 0.35-0.45 ms a frame in
		# vkQueuePresentKHR, 0.17-0.20 on its own thread; a race, every view, 7 alternating pairs: 505 -> 626 fps, frame median
		# 1.63 -> 1.37 ms, every pair faster. FM3_GD_PRESENT_THREAD=0: on the rendering thread)
		OS.set_environment("FM3_GD_PRESENT_THREAD", "1")
	if _frames == 3:
		_static_build()  # (the scene in the tree; before the merge, which leaves these meshes out)
	if _frames == 3 and _merge_setting() in ["1", "2"]:
		_merge_baked()
	if _frames == 3 and _ev("FM3_OCCLUDERS") == "1":
		_build_occluders()
	if _frames == 2 and _triple_layout != "":
		var layout = JSON.parse_string(FileAccess.get_file_as_string(_triple_layout))
		# (2026-12-10) A window already as wide as three 16:9 screens (fullscreen on an Eyefinity / Surround desktop:
		# on the user's 7680 x 1440 group the in-process viewer opens in exclusive fullscreen) is split in three. Before,
		# its whole width became each screen's: three 7680-wide views, the left one filling the display (the view
		# "pointing left") and three times the pixels (107-130 fps in-car instead of ~250).
		if root.size.x * 9 >= root.size.y * 16 * 2:
			_screen_size = Vector2i(root.size.x / 3, root.size.y)
		else:
			_screen_size = root.size
			root.size = Vector2i(_screen_size.x * 3, _screen_size.y)
			DisplayServer.window_set_size(root.size)
		_screens = TripleCameras.make_screens(root, _screen_size)
		_sun_layers()  # (offline the new cameras saw both suns, the track lit twice: every offline triple before 2026-12-12)
		root.disable_3d = true  # (the window's own camera: not a fourth view behind the three, 2026-12-05)
		for scr in _screens:
			scr["viewport"].mesh_lod_threshold = 0.0
			# (live: 4x by default, as the single view; 2026-12-05)
			scr["viewport"].msaa_3d = {2: Viewport.MSAA_2X, 4: Viewport.MSAA_4X, 8: Viewport.MSAA_8X}.get(_msaa if _msaa > 0 or _live_port <= 0 else 4, Viewport.MSAA_DISABLED)
		var game := _cam.global_transform
		for k in 3:
			var sc: Dictionary = layout["screens"][k]
			_screens[k]["rot_y"] = float(sc["rot_y"])
			TripleCameras.apply(_screens[k]["camera"], game, float(sc["rot_y"]), float(sc["size"]),
				Vector2(float(sc["offset"][0]), float(sc["offset"][1])), float(sc["near"]), maxf(float(sc["far"]), _cam.far))
		# (the main camera's far plane, >= 100 km: the layouts' 4 km cut FM3's sky dome (~5 km out) and the far
		# mountains, sky-coloured patches over Montserrat's top in the live triple view, 2026-12-05)
		print("world_view: triple screens from ", _triple_layout)
		# (2026-12-10: on the user's Eyefinity screens the middle screen showed a view turned left; what the window and
		# the containers really are there)
		var sc_ := DisplayServer.window_get_current_screen()
		print("world_view: triple window: screen %d size %s pos %s dpi %d scale %.2f; window %s at %s mode %d; root %s; containers %s" % [
			sc_, str(DisplayServer.screen_get_size(sc_)), str(DisplayServer.screen_get_position(sc_)), DisplayServer.screen_get_dpi(sc_),
			DisplayServer.screen_get_scale(sc_), str(DisplayServer.window_get_size()), str(DisplayServer.window_get_position()),
			DisplayServer.window_get_mode(), str(root.size), str(_screens.map(func(s_): return [(s_["container"] as Control).position, (s_["container"] as Control).size]))])
		for scr in _screens:
			_apply_aa_options(scr["viewport"] as Viewport)
		_expo_per_screen()
		_post_views()
		if _ev("FM3_MULTIVIEW") == "1":
			_mv_setup()
	if _frames == 2:
		var first := _scene.find_child("draw723", true, false) as Node3D
		if first:
			var mi := first as MeshInstance3D
			var v0: Vector3 = _surface_arrays(mi.mesh, 0)[Mesh.ARRAY_VERTEX][0] if mi and mi.mesh else Vector3.ZERO
			print("world_view: draw723 ", first.global_transform, " v0 ", v0, " world ", first.global_transform * v0, " screen ", _cam.unproject_position(first.global_transform * v0))
		print("world_view: camera ", _cam.global_transform)
	if _frames == 8 and not _screens.is_empty() and _live_port <= 0:  # (live: the three screens run on; 2026-12-05)
		var out := Image.create(_screen_size.x * 3, _screen_size.y, false, Image.FORMAT_RGBA8)
		for k in 3:
			var im: Image = _screens[k]["viewport"].get_texture().get_image() if _mv_vp == null else RenderingServer.texture_2d_layer_get(_mv_vp.get_texture().get_rid(), k)
			im.convert(Image.FORMAT_RGBA8)
			out.blit_rect(im, Rect2i(Vector2i.ZERO, _screen_size), Vector2i(_screen_size.x * k, 0))
		out.save_png(_out)
		print("world_view: saved ", _out)
		if _ev("FM3_SAVE_WINDOW") == "1":
			# (the window's picture: after the canvas, the exposure pass included)
			_root_picture().save_png(_out.get_basename() + "_window.png")
		if _bench == 0:
			quit(0)
		_bench_t0 = Time.get_ticks_usec()
	if _bench > 0 and _frames == 8 + 30:
		_hide_shader_test()  # (FM3_HIDE_SHADER, before the warm-up's end)
	if _bench > 0 and _frames == 8 + 60:
		_bench_t0 = Time.get_ticks_usec()  # (after 60 warm-up frames)
	if _bench > 0 and _frames == 8 + 60 + _bench and _sw != null:
		var ss_: Dictionary = _sw.call("stats")
		print("world_view: static at the end: ", ss_.get("visible_chunks"), " occluded ", ss_.get("occluded_chunks"))
		print("world_view: people per level ", ss_.get("people_levels"), " triangles ", ss_.get("people_triangles"))
		print("world_view: classes (mode, cut, two-sided, chunks, triangles, visible per view) ", ss_.get("class_info"))
		print("world_view: cone culled ", ss_.get("cone_culled"), " of chunks with cones ", ss_.get("cone_chunks"), " winding agrees ", ss_.get("cone_agree"))
	if _bench > 0 and _frames == 8 + 60 + _bench:
		var secs := (Time.get_ticks_usec() - _bench_t0) / 1e6
		print("world_view: bench %d frames in %.3f s = %.1f fps (%s, %d draws visible to the renderer)" % [_bench, secs, _bench / secs,
			"triple" if not _screens.is_empty() else "single", RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)])
		quit(0)
	if _ev("FM3_VRAM_LOG") == "1" and (_frames == 10 or _frames == 150):
		# (2026-12-07: Godot's own video memory by kind, MB)
		print("world_view: vram frame %d: total %.0f MB, textures %.0f, buffers %.0f (Performance monitors)" % [_frames,
			Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) / 1048576.0])
	if _pvs_shots_step():
		return false
	if _frames == 5 and _screens.is_empty():
		var img := _root_picture()
		img.save_png(_out)
		print("world_view: saved ", _out)
		if _bench == 0:
			quit(0)
	return false


# FM3_DRAW_CENSUS=1 (2026-12-05, where the triple screens' ~2,100 draws come from): every 5 s with the fps log, the
# surfaces each screen's (or the window's) camera has in its frustum, by kind: the node's top ancestor under the root
# and its material's shader (frustum and layers only: no occlusion, LOD or visibility ranges, so an upper bound).
func _draw_census() -> void:
	var cams: Array = []
	for scr in _screens:
		cams.append(scr["camera"])
	if cams.is_empty() and _cam != null:
		cams.append(_cam)
	var gis: Array = []
	var stack: Array = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is SubViewport:
			continue
		if n is GeometryInstance3D:
			gis.append(n)
		for c in n.get_children():
			stack.append(c)
	for ci in cams.size():
		var cam: Camera3D = cams[ci]
		var planes := cam.get_frustum()
		var by := {}
		var total := 0
		for gi_ in gis:
			var gi: GeometryInstance3D = gi_
			if not gi.is_visible_in_tree() or (gi.layers & cam.cull_mask) == 0:
				continue
			var box: AABB = gi.global_transform * gi.get_aabb()
			var inside := true
			for p in planes:
				var pl: Plane = p
				var far_pt := box.position + Vector3(box.size.x if pl.normal.x < 0.0 else 0.0,
					box.size.y if pl.normal.y < 0.0 else 0.0, box.size.z if pl.normal.z < 0.0 else 0.0)
				if pl.is_point_over(far_pt):
					inside = false
					break
			if not inside:
				continue
			var top: Node = gi
			while top.get_parent() != null and top.get_parent() != root:
				top = top.get_parent()
			var surf := 1
			var shader := "?"
			if gi is MeshInstance3D and (gi as MeshInstance3D).mesh != null:
				var mi := gi as MeshInstance3D
				surf = maxi(mi.mesh.get_surface_count(), 1)
				var m: Material = mi.material_override if mi.material_override != null else mi.get_active_material(0)
				if m is ShaderMaterial and (m as ShaderMaterial).shader != null:
					shader = (m as ShaderMaterial).shader.resource_path.get_file().get_basename()
				elif m != null:
					shader = m.get_class()
			elif gi is MultiMeshInstance3D:
				shader = "multimesh"
			var tn := str(top.name)
			var key := "%s/%s" % [tn.substr(0, 18).rstrip("0123456789_"), shader]
			by[key] = int(by.get(key, 0)) + surf
			total += surf
		var keys := by.keys()
		keys.sort_custom(func(a, b): return int(by[a]) > int(by[b]))
		var parts := []
		for k in keys.slice(0, 14):
			parts.append("%s %d" % [k, by[k]])
		print("world_view: census view %d: %d surfaces in frustum; %s" % [ci, total, ", ".join(parts)])


# FM3_WASTE_CENSUS=1 (2026-12-09 night, the triple's off-screen work): every 5 s with the fps log, per screen, what its
# camera sends the GPU against what lies in its view. Sent: every visible mesh (PVS and layers applied) whose box
# touches the frustum, as Godot culls. Of those, the triangles with some part inside the frustum; a triangle whose
# corners all lie beyond one plane is off-screen work (vertex shading, then clipped). "Empty draws": surfaces sent
# with no triangle in view. Back faces and occlusion are not counted (both still cost their vertices).
var _waste_n := 0


func _waste_census() -> void:
	_waste_n += 1
	if _waste_n % 2 == 0:
		return  # (every 10 s: a census takes a while)
	var t0_ := Time.get_ticks_msec()
	var cams: Array = []
	for scr in _screens:
		cams.append(scr["camera"])
	if cams.is_empty() and _cam != null:
		cams.append(_cam)
	var mis: Array = []
	var stack: Array = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is SubViewport:
			continue
		if n is MeshInstance3D:
			mis.append(n)
		for c in n.get_children():
			stack.append(c)
	var all_s := PackedStringArray()
	for ci in cams.size():
		var cam: Camera3D = cams[ci]
		var planes := cam.get_frustum()
		var surf_ := 0
		var empty_ := 0
		var sent_ := 0
		var inv_ := 0
		var by_sent := {}
		var by_in := {}
		var chk := [0, 0, 0, 0]  # (cross-check on every 97th vertex: planes in / out x unproject in / out)
		var vsz := Vector2(cam.get_viewport().get_visible_rect().size)
		for mi_ in mis:
			var mi: MeshInstance3D = mi_
			if mi.mesh == null or not mi.is_visible_in_tree() or (mi.layers & cam.cull_mask) == 0:
				continue
			var gx := mi.global_transform
			var box: AABB = gx * mi.get_aabb()
			var inside := true
			var all_in := true
			for p in planes:
				var pl: Plane = p
				var far_pt := box.position + Vector3(box.size.x if pl.normal.x < 0.0 else 0.0,
					box.size.y if pl.normal.y < 0.0 else 0.0, box.size.z if pl.normal.z < 0.0 else 0.0)
				if pl.is_point_over(far_pt):
					inside = false
					break
				var near_pt := box.position + Vector3(box.size.x if pl.normal.x >= 0.0 else 0.0,
					box.size.y if pl.normal.y >= 0.0 else 0.0, box.size.z if pl.normal.z >= 0.0 else 0.0)
				if pl.is_point_over(near_pt):
					all_in = false
			if not inside:
				continue
			var inv := gx.affine_inverse()
			var lp: Array[Plane] = []
			for p in planes:
				lp.append(inv * (p as Plane))
			var top: Node = mi
			while top.get_parent() != null and top.get_parent() != root and top.get_parent() != _scene:
				top = top.get_parent()
			var kind := str(top.name).substr(0, 14).rstrip("0123456789_")
			for s in mi.mesh.get_surface_count():
				var a := _surface_arrays(mi.mesh, s)
				var vs: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
				var ix: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
				var nt := (ix.size() if ix.size() > 0 else vs.size()) / 3
				surf_ += 1
				sent_ += nt
				var nin := nt
				if not all_in:
					var oc := PackedInt32Array()
					oc.resize(vs.size())
					for vi in vs.size():
						var v := vs[vi]
						var c := 0
						for k in lp.size():
							if lp[k].is_point_over(v):
								c |= 1 << k
						oc[vi] = c
						if vi % 97 == 0:
							var w_ := gx * v
							var sp := cam.unproject_position(w_)
							var on_ := not cam.is_position_behind(w_) and sp.x >= 0.0 and sp.y >= 0.0 and sp.x <= vsz.x and sp.y <= vsz.y
							chk[(0 if c == 0 else 2) + (0 if on_ else 1)] += 1
					nin = 0
					if ix.size() > 0:
						for t in nt:
							if (oc[ix[3 * t]] & oc[ix[3 * t + 1]] & oc[ix[3 * t + 2]]) == 0:
								nin += 1
					else:
						for t in nt:
							if (oc[3 * t] & oc[3 * t + 1] & oc[3 * t + 2]) == 0:
								nin += 1
				inv_ += nin
				if nin == 0:
					empty_ += 1
				by_sent[kind] = int(by_sent.get(kind, 0)) + nt
				by_in[kind] = int(by_in.get(kind, 0)) + nin
		var keys := by_sent.keys()
		keys.sort_custom(func(a_, b_): return int(by_sent[a_]) > int(by_sent[b_]))
		var parts := []
		for k in keys.slice(0, 6):
			parts.append("%s %.2f/%.2f M" % [k, int(by_sent[k]) / 1e6, int(by_in[k]) / 1e6])
		all_s.append("view %d: %d draws (%d with nothing in view), %.2f M triangles sent, %.2f M in view (%.0f %%); by part sent/in: %s" % [
			ci, surf_, empty_, sent_ / 1e6, inv_ / 1e6, 100.0 * inv_ / maxi(sent_, 1), ", ".join(parts)])
		all_s.append("view %d check: planes in & on screen %d, planes in & off %d, planes out & on %d, both out %d; mode %d size %.3f offset %s near %.2f far %.0f vp %s fwd %s" % [
			ci, chk[0], chk[1], chk[2], chk[3], cam.projection, cam.size, str(cam.frustum_offset), cam.near, cam.far, str(vsz), str(-cam.global_basis.z)])
	var p_ := _cam.global_position if _cam != null else Vector3.ZERO
	print("world_view: waste census at (%.0f, %.0f, %.0f), in-car %s, %d ms:" % [p_.x, p_.y, p_.z, str(_merge_in_car), Time.get_ticks_msec() - t0_])
	for s_ in all_s:
		print("world_view: waste " + s_)


# The wheels' and brakes' shadows (2026-12-05, fewer shadow draws: each car's 44 wheel / brake surfaces each cast into
# every cascade of every view). From the sun the wheel's outline is its tyre and, through the tyre's ring, its rim
# faces; the brakes, the inner barrel, the emblem and the motion-blur shells lie inside that. FM3_WHEEL_SHADOW=lite:
# only the tyre, the rim and the outer rim cast (11 -> 3 a wheel). FM3_WHEEL_SHADOW_AB=1 (tests): the mode flips with
# every fps-log tick (logged), and while the game is paused a picture before and two after a flip are saved
# (out\live\..., wsab_*.png: the second pair is the noise floor).
var _wheel_minor_parts: Array = []
var _wheel_shadow_mode := 1 if _ev("FM3_WHEEL_SHADOW") == "lite" else 0
var _wsab_shots := 0
var _wsab_frame := -1


static func _wheel_shadow_minor(nm: String) -> bool:
	var k := nm.to_lower()
	if k.contains("_tire_") or k.contains("_outer_rim_"):
		return false
	if k.contains("_rim_") and not (k.contains("_blur_rim_") or k.contains("_inner_rim_")):
		return false
	return true


func _wheel_shadow_set(mode: int) -> void:
	_wheel_shadow_mode = mode
	var cs := GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if mode == 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	for m in _wheel_minor_parts:
		if is_instance_valid(m):
			(m as GeometryInstance3D).cast_shadow = cs


func _wheel_shadow_ab_tick() -> void:
	print("world_view: fps log: wsh mode %d" % _wheel_shadow_mode)
	var paused := _race_started and not _race_running() and _wsab_shots < 2 and _wsab_frame < 0
	if paused:
		_root_picture().save_png(_wsab_path("a"))
		_wsab_frame = _frames
	_wheel_shadow_set(1 - _wheel_shadow_mode)


func _wsab_path(tag: String) -> String:
	var d := _ev("FM3_WSAB_DIR") if _ev("FM3_WSAB_DIR") != "" else OS.get_user_data_dir()
	return d.path_join("wsab_%d_%s.png" % [_wsab_shots, tag])


func _wheel_shadow_ab_frame() -> void:
	if _wsk_frame >= 0 and (_frames == _wsk_frame + 4 or _frames == _wsk_frame + 8):
		_screens_picture().save_png(_wsab_path("%s_%d_%s" % [_ab_tag, _wsk_shots, "b" if _frames == _wsk_frame + 4 else "c"]))
		if _frames == _wsk_frame + 8:
			print("world_view: %s A/B pictures %d saved (a: before the switch, b / c: after; skins off %s, merge off %s)" % [_ab_tag, _wsk_shots, str(_wskin_off), str(_bmerge_off)])
			_wsk_shots += 1
			_wsk_frame = -1
	if _wsab_frame < 0:
		return
	if _frames == _wsab_frame + 4:
		_root_picture().save_png(_wsab_path("b"))
	elif _frames == _wsab_frame + 8:
		_root_picture().save_png(_wsab_path("c"))
		print("world_view: wheel shadow A/B pictures %d saved (a: mode %d, b / c: mode %d)" % [_wsab_shots, 1 - _wheel_shadow_mode, _wheel_shadow_mode])
		_wsab_shots += 1
		_wsab_frame = -1


# FM3_MULTIVIEW=1 (2026-12-06; godot/triple_xr.gd): the triple screens as the views of ONE multiview render (one cull,
# one draw-list recording for all three) instead of three SubViewports. The screens' cameras stay (their transforms and
# projections are the views); their viewports stop drawing and each screen shows its layer of the multiview target.
var _mv_vp: SubViewport = null
var _mv_cam: Camera3D = null
var _mv_rects: Array = []
var _mv_on := false


func _mv_setup() -> void:
	var iface = load("res://triple_xr.gd").new()
	for scr in _screens:
		iface.cams.append(scr["camera"])
	iface.size = Vector2(_screen_size)
	XRServer.add_interface(iface)
	XRServer.primary_interface = iface
	if not iface.initialize():
		print("world_view: multiview: the XR interface did not start")
		return
	var src: SubViewport = _screens[1]["viewport"]
	_mv_vp = SubViewport.new()
	_mv_vp.name = "Multiview"
	_mv_vp.size = _screen_size
	_mv_vp.use_xr = true
	for prop in ["msaa_3d", "screen_space_aa", "use_taa", "use_debanding", "use_hdr_2d", "mesh_lod_threshold",
			"positional_shadow_atlas_size", "use_occlusion_culling", "scaling_3d_mode", "scaling_3d_scale",
			"texture_mipmap_bias", "anisotropic_filtering_level"]:
		if prop in src:
			_mv_vp.set(prop, src.get(prop))
	_mv_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_mv_cam = Camera3D.new()
	_mv_vp.add_child(_mv_cam)
	root.add_child(_mv_vp)
	_mv_cam.current = true
	var sh := Shader.new()
	sh.code = "shader_type canvas_item;
uniform sampler2DArray views : filter_nearest;
uniform int layer = 0;
void fragment() { COLOR = texture(views, vec3(UV, float(layer))); }
"
	for k in _screens.size():
		var scr: Dictionary = _screens[k]
		var r := ColorRect.new()
		r.set_anchors_preset(Control.PRESET_FULL_RECT)
		r.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var m := ShaderMaterial.new()
		m.shader = sh
		m.set_shader_parameter("layer", k)
		m.set_shader_parameter("views", _mv_vp.get_texture())  # (its RD texture is a view of the 3-layer target array)
		r.material = m
		(scr["container"] as Control).add_child(r)
		_mv_rects.append(r)
	print("world_view: multiview: the %d screens in one render (%dx%d a view)" % [_screens.size(), _screen_size.x, _screen_size.y])
	_mv_set(true)


# The screens drawn by the multiview render (on) or by their own viewports (off).
func _mv_set(on: bool) -> void:
	_mv_on = on
	_mv_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if on else SubViewport.UPDATE_DISABLED
	for scr in _screens:
		(scr["viewport"] as SubViewport).render_target_update_mode = SubViewport.UPDATE_DISABLED if on else SubViewport.UPDATE_ALWAYS
	for r in _mv_rects:
		(r as CanvasItem).visible = on


# Each frame: the multiview camera takes the screens' camera settings (masks, environment).
func _mv_sync() -> void:
	if _mv_vp == null:
		return
	var c: Camera3D = _screens[1]["camera"]
	_mv_cam.cull_mask = c.cull_mask
	_mv_cam.environment = c.environment
	_mv_cam.attributes = c.attributes
	_mv_cam.near = c.near
	_mv_cam.far = c.far
	_mv_cam.global_transform = c.global_transform


# The game's visibility cells (2026-12-06, FM3_PVS=1; tools/fm3_pvs_cells.py -> <scene>_pvs.json): the track's .pvs lists
# per cell (a section of the lap) the instances seen from it; the camera's cell is the one of the nearest point of the
# layout's AI line, and the nodes none of whose instances that cell (and its neighbours) sees are hidden from the views:
# drawn as shadows only when they cast one (their shadows can fall where the camera looks), else their layer mask 0. At
# the RenderingServer only, so the nodes' own visible / layers (layouts, the merge) stay as they are. Off (all shown)
# when the camera is more than 25 m from the line (free cameras, photo mode, trackside TV cameras). On by default live
# when <scene>_pvs.json exists (FM3_PVS=0 off); offline and with --fly only with FM3_PVS=1.
var _pvs := {}
var _pvs_nodes: Array = []  # node index -> MeshInstance3D or null
var _pvs_on := true
var _pvs_vis := OS.get_environment("FM3_PVS_VIS") != "0"
var _pvs_cell := -1
var _pvs_lay := -1
var _pvs_hidden: Array = []  # MeshInstance3D hidden now
var _pvs_pt := 0
var _pvs_frame := 0
var _pvs_dbg := ""
var _sbfps_mode := 0  # (FM3_SBFPS_TOGGLE)
var _tick_mode := -1  # (FM3_TICK_TOGGLE)
var _skip_mode := 0  # (FM3_PRESENT_TOGGLE: the game presents by default)
var _scale_mode := 0  # (FM3_SCALE_TOGGLE)
var _gpu_mode := 0  # (FM3_GPU_TOGGLE)
var _maxperf_mode := 0  # (FM3_MAXPERF_TOGGLE)
var _cubehz_mode := 0  # (FM3_CUBEHZ_TOGGLE)
var _shadow_sun: DirectionalLight3D = null  # (the shadowed sun: FM3_SPLITS_TOGGLE)
# (2026-12-09) The live cube without the small things (FM3_CUBE_LITE=1; FM3_CUBELITE_TOGGLE=1 same-boot A/B): the
# blended decals (fm3_baked_blend, fm3_blend_alpha: road lines, edges) and the cut-outs (fences, tree and crowd cards)
# left out of its faces; at 128 px and the paint's blur they hardly show. Sources get CUBE_SKIP_LAYER instead of the
# layers the cube's cameras see; the hybrid's cube-only merged cut-outs are hidden.
var _cubelite_on := _ev("FM3_CUBE_LITE") == "1"
var _cubelite_nodes := []  # [GeometryInstance3D, its layers, its visibility]


func _cubelite_apply() -> void:
	if _live_cube_cams.is_empty():
		return
	for e_ in _cubelite_nodes:
		if is_instance_valid(e_[0]):
			(e_[0] as GeometryInstance3D).layers = int(e_[1])
			(e_[0] as GeometryInstance3D).visible = bool(e_[2])
	_cubelite_nodes = []
	if not _cubelite_on:
		return
	var cmask_ := (_live_cube_cams[0] as Camera3D).cull_mask
	var lite_ := [BAKED_BLEND_SHADER, BLEND_ALPHA_SHADER, BAKED_CUT_SHADER, BAKED_ARRAY1_CUT_SHADER]
	var n_ := 0
	for c_ in root.find_children("*", "MeshInstance3D", true, false):
		var mi_ := c_ as MeshInstance3D
		if mi_.mesh == null or (mi_.layers & cmask_) == 0:
			continue
		var m_ := mi_.get_active_material(0)
		if not (m_ is ShaderMaterial) or (m_ as ShaderMaterial).shader == null or not lite_.has(_shader_base((m_ as ShaderMaterial).shader)):
			continue
		_cubelite_nodes.append([mi_, mi_.layers, mi_.visible])
		if mi_.layers == MERGE_CUBE_LAYER:
			mi_.visible = false  # (a cube-only merged mesh)
		else:
			mi_.layers = (mi_.layers & ~cmask_) | CUBE_SKIP_LAYER
		n_ += 1
	print("world_view: cube lite: %d meshes out of the cube's faces" % n_)
var _cubeoff_mode := 0  # (FM3_CUBEOFF_TOGGLE)
var _gpu_msaa0 := -1


func _pvs_init(gltf_path: String, scene: Node) -> void:
	_pvs = {}
	# (on by default live, when the scene has its cells; offline and flying only with FM3_PVS=1; FM3_PVS=0 off)
	var want := _ev("FM3_PVS") == "1" or _ev("FM3_PVS_TOGGLE") == "1" or (_ev("FM3_PVS") != "0" and _live_port > 0 and not _fly)
	if not want:
		return
	var jf := gltf_path.get_basename() + "_pvs.json"
	if not FileAccess.file_exists(jf):
		print("world_view: pvs: no %s" % jf)
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string(jf))
	if not j is Dictionary:
		return
	_pvs = j
	var by_name := {}
	for n in scene.find_children("*", "MeshInstance3D", true, false):
		by_name[String(n.name)] = n
	_pvs_nodes = []
	var found := 0
	for nm in j["nodes"]:
		var mi = by_name.get(String(nm))
		_pvs_nodes.append(mi)
		found += int(mi != null)
	print("world_view: pvs: %d of %d nodes found, layouts %s" % [found, _pvs_nodes.size(), str((j["layouts"] as Dictionary).keys())])
	if found < 0.99 * _pvs_nodes.size():
		# (2026-12-13: cells of an older build of the scene: their names are other meshes now, and wrong ones would be hidden)
		push_error("pvs: %s does not belong to this build of the scene (tools/fm3_pvs_cells.py): not used" % jf.get_file())
		_pvs = {}
		_pvs_nodes = []


func _pvs_show(mi: MeshInstance3D) -> void:
	if is_instance_valid(mi):
		RenderingServer.instance_geometry_set_cast_shadows_setting(mi.get_instance(), mi.cast_shadow as RenderingServer.ShadowCastingSetting)
		RenderingServer.instance_set_layer_mask(mi.get_instance(), mi.layers)
		RenderingServer.instance_set_visible(mi.get_instance(), mi.is_visible_in_tree())


func _pvs_tick() -> void:
	if _pvs.is_empty():
		return
	_pvs_frame += 1
	if _pvs_frame % 4 != 1 and _pvs_cell != -2:
		return
	var cam: Camera3D = (_screens[1]["camera"] if _screens.size() == 3 else _cam)
	var lay := str(_layout if _layout >= 0 else _layout_default)
	var cell := -1
	_pvs_dbg = "layout %s, camera %s" % [lay, str(cam != null)]
	if _pvs_on and cam != null and (_pvs["layouts"] as Dictionary).has(lay):
		var L: Dictionary = _pvs["layouts"][lay]
		var pts: Array = L["points"]
		var p := _view_xf.origin if _view_set else cam.global_position
		var best := 1e18
		var bi := -1
		for i in pts.size():
			var q: Array = pts[i]
			var d := (p.x - float(q[0])) * (p.x - float(q[0])) + (p.z - float(q[1])) * (p.z - float(q[1]))
			if d < best:
				best = d
				bi = i
		_pvs_dbg = "camera %s, line %.0f m away, layout %s" % [str(p.round()), sqrt(best), lay]
		if bi >= 0 and best < 25.0 * 25.0:
			cell = int(L["cell"][bi])
			_pvs_pt = bi
	if cell == _pvs_cell and lay == str(_pvs_lay):
		return
	# (2026-12-20: only what differs from the last cell is switched: every hidden node shown and most hidden again was ~4 ms of
	# script and another ~5 of drawing at each new cell, a 10 ms frame about once a second)
	var was_ := {}
	for mi in _pvs_hidden:
		was_[mi] = true
	_pvs_hidden = []
	_pvs_cell = cell
	_pvs_lay = int(lay)
	if cell < 0:
		for mi in was_:
			_pvs_show(mi)
		_static_hidden(false)
		return
	for k in _pvs["layouts"][lay]["hide"][cell]:
		var mi = _pvs_nodes[int(k)]
		if mi == null or not is_instance_valid(mi) or not (mi as MeshInstance3D).visible:
			continue
		if was_.erase(mi):
			_pvs_hidden.append(mi)
			continue
		if (mi as MeshInstance3D).cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			RenderingServer.instance_geometry_set_cast_shadows_setting((mi as MeshInstance3D).get_instance(), RenderingServer.SHADOW_CASTING_SETTING_SHADOWS_ONLY)
		elif _pvs_vis:
			# (2026-12-07) hidden from the RenderingServer: out of its culling tree (a layer mask of 0 left the node in the
			# tree, tested by every view's culling each frame); FM3_PVS_VIS=0 the layer mask
			RenderingServer.instance_set_visible((mi as MeshInstance3D).get_instance(), false)
		else:
			RenderingServer.instance_set_layer_mask((mi as MeshInstance3D).get_instance(), 0)
		_pvs_hidden.append(mi)
	for mi in (_merge_pvs.get(cell, []) if _merge_pvs_on else []):
		if not is_instance_valid(mi):
			continue
		if not was_.erase(mi):
			RenderingServer.instance_set_visible((mi as MeshInstance3D).get_instance(), false)  # (merged: cast no shadow)
		_pvs_hidden.append(mi)
	for mi in was_:
		_pvs_show(mi)
	_static_hidden(false)
	if _ev("FM3_PVS_LOG") == "1":
		print("world_view: pvs: layout %s cell %d (line point %d): %d nodes hidden" % [lay, cell, _pvs_pt, _pvs_hidden.size()])


# The PVS check (2026-12-06, FM3_PVS_SHOTS=<file>: lines "fx,fy,fz tx,ty,tz name", glTF space; single view): each camera
# drawn with the cells' hiding on, off, and on again, <out dir>/<name>_on.png, _off.png, _on2.png (the game time held:
# on vs on2 = what differs anyway, e.g. waving trees); on vs off no more than that = nothing seen was hidden. Then quits.
var _shots: Array = []
var _shot_i := -1
var _shot_phase := 0
var _shot_wait := 0


func _pvs_shots_step() -> bool:
	if _ev("FM3_PVS_SHOTS") == "" or _pvs.is_empty() or not _screens.is_empty() or _frames < 5:
		return false
	if _shot_i < 0:
		for ln in FileAccess.get_file_as_string(_ev("FM3_PVS_SHOTS")).split("\n", false):
			var f := ln.strip_edges().split(" ", false)
			if f.size() >= 3:
				_shots.append(f)
		_shot_i = 0
		_shot_phase = 0
		_shot_wait = -1
	if _shot_i >= _shots.size():
		print("world_view: pvs shots done: %d" % _shots.size())
		quit(0)
		return true
	var f: PackedStringArray = _shots[_shot_i]
	if _shot_wait < 0:
		var a := f[0].split(",")
		var b := f[1].split(",")
		_cam.look_at_from_position(Vector3(float(a[0]), float(a[1]), float(a[2])), Vector3(float(b[0]), float(b[1]), float(b[2])), Vector3.UP)
		_pvs_on = _shot_phase != 1
		_pvs_frame = 0  # (the next tick looks again)
		_shot_wait = int(_ev("FM3_PVS_SHOT_WAIT")) if _ev("FM3_PVS_SHOT_WAIT").is_valid_int() else 30
		return true
	_shot_wait -= 1
	if _shot_wait > 0:
		return true
	var tag: String = ["on", "off", "on2"][_shot_phase]
	var path := _out.get_base_dir().path_join("%s_%s.png" % [f[2], tag])
	_root_picture().save_png(path)
	print("world_view: pvs shot %s %s: cell %d, %d hidden" % [f[2], tag, _pvs_cell, _pvs_hidden.size()])
	_shot_phase += 1
	if _shot_phase == 3:
		_shot_phase = 0
		_shot_i += 1
	_shot_wait = -1
	return true


# Anti-aliasing / resolution options for the 3D views (2026-12-06, measuring the GPU-bound frame's options; tests):
# FM3_SCALE3D=<0..1> the 3D resolution with FM3_SCALE_MODE=bilinear|fsr|fsr2 (default fsr2 when scaled); FM3_SSAA=fxaa|
# smaa (screen-space anti-aliasing). The default (none set) is as before: MSAA from --msaa / live 4x.
func _apply_aa_options(vp: Viewport) -> void:
	if _ev("FM3_SCALE3D") != "" or _ev("FM3_SCALE_MODE") != "":
		var mode := _ev("FM3_SCALE_MODE") if _ev("FM3_SCALE_MODE") != "" else "fsr2"
		vp.scaling_3d_mode = {"bilinear": Viewport.SCALING_3D_MODE_BILINEAR, "fsr": Viewport.SCALING_3D_MODE_FSR,
			"fsr2": Viewport.SCALING_3D_MODE_FSR2}.get(mode, Viewport.SCALING_3D_MODE_FSR2)
		vp.scaling_3d_scale = float(_ev("FM3_SCALE3D")) if _ev("FM3_SCALE3D") != "" else 1.0
	if _ev("FM3_SSAA") != "":
		vp.screen_space_aa = {"fxaa": Viewport.SCREEN_SPACE_AA_FXAA, "smaa": Viewport.SCREEN_SPACE_AA_SMAA}.get(_ev("FM3_SSAA"), Viewport.SCREEN_SPACE_AA_DISABLED)
	if _frames <= 3:
		print("world_view: 3D options: msaa %d, scaling mode %d at %.2f, screen-space aa %d" % [vp.msaa_3d, vp.scaling_3d_mode, vp.scaling_3d_scale, vp.screen_space_aa])


# The sun glow left out of the frame while the sun's disc is on no screen (2026-12-06): its shader shows nothing then
# (it needs 5 % of its samples over the disc on screen), but its depth read made Godot copy every screen's depth each
# frame (0.23 ms of GPU a triple frame). At the RenderingServer only (the node's own visible stays the layouts').
# FM3_FLARE_CULL=0: always drawn.
func _flare_cull() -> void:
	if _flare_nodes.is_empty() or _ev("FM3_FLARE_CULL") == "0":
		return
	var cams: Array = []
	if _screens.is_empty():
		cams.append(_cam)
	else:
		for scr in _screens:
			cams.append(scr["camera"])
	var d := _sun_to.normalized()
	var r := d.cross(Vector3.UP if absf(d.y) < 0.999 else Vector3.RIGHT).normalized()
	var u := r.cross(d)
	var m := 0.0118 * 1.5  # (the disc's angular radius, with a margin)
	var seen := false
	for c in cams:
		var cam := c as Camera3D
		if cam == null:
			continue
		var o := cam.global_position
		for off in [Vector2.ZERO, Vector2(m, 0), Vector2(-m, 0), Vector2(0, m), Vector2(0, -m)]:
			if cam.is_position_in_frustum(o + (d + r * off.x + u * off.y) * 1000.0):
				seen = true
				break
		if seen:
			break
	for n in _flare_nodes:
		if is_instance_valid(n):
			RenderingServer.instance_set_visible((n as MeshInstance3D).get_instance(), seen and (n as MeshInstance3D).is_visible_in_tree())


# The game's final pass on each triple screen's own picture (2026-12-06; FM3_EXPO_PER_SCREEN=0: over the whole window
# as before): the screens' containers draw their viewports through the exposure shader reading TEXTURE, so Godot no
# longer copies the 7680 x 1440 window for the full-screen pass's screen read. The same uniforms, copied each frame from
# the window pass's material (_expo_sync); the HUD (layer 100) was above that pass and stays so.
func _expo_per_screen() -> void:
	if _expo_mat == null or _expo_rect == null or _screens.is_empty() or _ev("FM3_EXPO_PER_SCREEN") == "0":
		return
	var src := (_expo_mat.shader as Shader).code
	var code := src.replace("uniform sampler2D screen_tex : hint_screen_texture, filter_nearest;", "").replace("texture(screen_tex, SCREEN_UV)", "texture(TEXTURE, UV)")
	if code == src or code.contains("screen_tex"):
		print("world_view: exposure per screen: the shader's screen read not found, left as it was")
		return
	var sh := Shader.new()
	sh.code = code
	_expo_screen_mats.clear()
	for scr in _screens:
		var m := ShaderMaterial.new()
		m.shader = sh
		(scr["container"] as CanvasItem).material = m
		_expo_screen_mats.append(m)
	_expo_rect.visible = false
	_expo_sync()
	print("world_view: exposure: the game's final pass on each screen's picture")


func _expo_sync() -> void:
	if _expo_screen_mats.is_empty():
		return
	for u in (_expo_mat.shader as Shader).get_shader_uniform_list():
		var n: StringName = u["name"]
		if n == &"screen_tex":
			continue
		var v = _expo_mat.get_shader_parameter(n)
		for m in _expo_screen_mats:
			(m as ShaderMaterial).set_shader_parameter(n, v)


# The wheels as one skinned mesh per car (2026-12-07, the user: "do 2"; FM3_WHEEL_SKIN=0: the separate parts as before).
# A car's wheels were ~44 separate draws (4 wheels x ~11 parts: tyre, rims, blur meshes, discs), in every screen, the
# cube's faces and the shadow passes. Now each car's wheel parts (wheel index >= 0) are baked, in their attach-time pose
# (the part's offset), into one mesh per group, one surface per material, each vertex bound to its wheel's bone; the
# groups split what is per instance: the speed blur's fade (blur meshes in, the sharp rims out), the shadow casting and
# the render layers at attach time. Four bones a car follow the same spun wheel moves the parts did (_wheel_skins_sync).
# The parts stay in _car_parts (their nodes keep everything else working) but lose their meshes (kept in meta
# "fm3_wskin_mesh") and leave the placement; each group copies, every frame, the visibility, shadow casting, layers and
# track_shade of one of its parts.
var _wskin_gen := -1
var _wskin_off := false  # (FM3_WSKIN_TOGGLE: the parts drawn instead, for now)
var _wsk_shots := 0
var _wsk_frame := -1
var _wskins := {}  # car -> {"count": wheel parts baked, "skel": RID, "groups": [{"inst": RID, "rep": MeshInstance3D, "kind": int, "mesh": ArrayMesh, "state": Array}]}


func _wheel_skin_on() -> bool:
	# (opt-in since 2026-12-07 evening: with the live race GPU-bound, the skins' compute skinning (~100k wheel vertices a
	# car, every frame) cost more than their ~440 draws saved: same boot 223.5 vs 229 fps median, parts faster. FM3_WSKIN_TOGGLE
	# needs FM3_WHEEL_SKIN=1)
	return _ev("FM3_WHEEL_SKIN") == "1"


# (Re)builds the skin of every car whose wheel parts changed since its last build.
func _wheel_skins_update() -> void:
	if not _wheel_skin_on():
		return
	var by_car := {}
	for part in _car_parts:
		if int(part[3]) < 0 or part[7] != null or not (part[0] is MeshInstance3D) or not is_instance_valid(part[0]):
			continue
		var mi := part[0] as MeshInstance3D
		if mi.mesh == null and not mi.has_meta("fm3_wskin_mesh"):
			continue
		if not mi.get_children().is_empty() or mi.material_overlay != null:
			continue  # (kept apart: children follow the node, an overlay is per node)
		if not by_car.has(part[1]):
			by_car[part[1]] = []
		by_car[part[1]].append(part)
	for car in _wskins.keys():
		if not by_car.has(car):
			_wheel_skin_free(car)
	for car in by_car:
		var parts: Array = by_car[car]
		if _wskins.has(car) and int(_wskins[car]["count"]) == parts.size():
			continue
		_wheel_skin_free(car)
		_wheel_skin_build(car, parts)


func _wheel_skin_free(car) -> void:
	if not _wskins.has(car):
		return
	var s: Dictionary = _wskins[car]
	for g in s["groups"]:
		RenderingServer.free_rid(g["inst"])
	RenderingServer.free_rid(s["skel"])
	_wskins.erase(car)


func _wheel_skin_build(car, parts: Array) -> void:
	# (the hubs first: _wheel_hub reads the parts' meshes once and keeps the result)
	if _wheel_inv.has(car):
		for k in 4:
			_wheel_hub(car, k, Vector3.ZERO)
	var groups := {}  # [kind, cast, layers] -> {material -> [[arrays, offset, wk], ...]}
	var sigs := {}  # material content -> the first material with it
	var reps := {}
	var scenario := RID()
	for part in parts:
		var mi := part[0] as MeshInstance3D
		var mesh: Mesh = mi.get_meta("fm3_wskin_mesh") if mi.has_meta("fm3_wskin_mesh") else mi.mesh
		if mesh == null:
			continue
		if not scenario.is_valid() and mi.is_inside_tree():
			scenario = mi.get_world_3d().scenario
		var kind := int(part[4]) if int(part[4]) >= 0 and int(part[4]) < 2 else -1
		var key := [kind, int(part[6]), int(mi.layers)]
		if not groups.has(key):
			groups[key] = {}
			reps[key] = mi
		for s in mesh.get_surface_count():
			var mat: Material = mi.material_override if mi.material_override != null else (mi.get_surface_override_material(s) if mi.get_surface_override_material(s) != null else mesh.surface_get_material(s))
			# (by content, not by object: each part has its own copy of its material, the four tyres alike)
			var sig := _material_sig(mat)
			if not sigs.has(sig):
				sigs[sig] = mat
			mat = sigs[sig]
			if not groups[key].has(mat):
				groups[key][mat] = []
			groups[key][mat].append([_surface_arrays(mesh, s), part[2] as Transform3D, int(part[3])])
	if not scenario.is_valid():
		return
	var skel := RenderingServer.skeleton_create()
	RenderingServer.skeleton_allocate_data(skel, 4)
	var out := {"count": parts.size(), "skel": skel, "groups": []}
	var verts := 0
	for key in groups:
		var am := ArrayMesh.new()
		for mat in groups[key]:
			var arr := _wheel_skin_arrays(groups[key][mat])
			if arr.is_empty():
				continue
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
			am.surface_set_material(am.get_surface_count() - 1, mat)
			verts += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		if am.get_surface_count() == 0:
			continue
		var inst := RenderingServer.instance_create2(am.get_rid(), scenario)
		RenderingServer.instance_attach_skeleton(inst, skel)
		out["groups"].append({"inst": inst, "rep": reps[key], "kind": int(key[0]), "mesh": am, "state": []})
	_wskins[car] = out
	for part in parts:
		var mi := part[0] as MeshInstance3D
		if not mi.has_meta("fm3_wskin_mesh"):
			mi.set_meta("fm3_wskin_mesh", mi.mesh)
		mi.mesh = null
	var draws := 0
	for g in out["groups"]:
		draws += (g["mesh"] as ArrayMesh).get_surface_count()
	print("world_view: wheel skin %08X: %d parts -> %d instance(s), %d surfaces, %d vertices" % [car, parts.size(), out["groups"].size(), draws, verts])


# One surface from the parts' surfaces of one material: positions / normals / tangents into the wheel's attach frame,
# bones = the wheel, weight 1; arrays a part lacks filled with defaults (so the layouts match).
func _wheel_skin_arrays(items: Array, skin := true) -> Array:
	# (2026-12-08: in C++ with our build (FM3Live.bake_arrays, the same steps): this loop took 60-80 ms a car, a hitch at
	# every merge build, ~70 a race with the merges rebuilt after damage)
	var nat_ = _fm3_live()
	if nat_ != null and nat_.has_method("bake_arrays"):
		return nat_.call("bake_arrays", items, skin)
	var has := {}
	for it in items:
		var a: Array = it[0]
		for t in [Mesh.ARRAY_NORMAL, Mesh.ARRAY_TANGENT, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2]:
			if a[t] != null:
				has[t] = true
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var tan := PackedFloat32Array()
	var col := PackedColorArray()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var idx := PackedInt32Array()
	var bones := PackedInt32Array()
	var wts := PackedFloat32Array()
	# (the paint's damage amounts, CUSTOM0 one float a vertex (_surface_mesh): carried over, 0 where a part has none)
	var has_c0 := false
	var w_c0 := 1  # (two with the cockpit's bump UV, 2026-12-13)
	for it in items:
		var a0: Array = it[0]
		if a0.size() > Mesh.ARRAY_CUSTOM0 and a0[Mesh.ARRAY_CUSTOM0] != null:
			has_c0 = true
			w_c0 = maxi(w_c0, _c0_width(a0))
	var c0 := PackedFloat32Array()
	for it in items:
		var a: Array = it[0]
		var xf: Transform3D = it[1]
		var wk: int = it[2]
		var p: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var n := p.size()
		var base := pos.size()
		pos.append_array(xf * p)
		if has_c0:
			var src_c0 = a[Mesh.ARRAY_CUSTOM0] if a.size() > Mesh.ARRAY_CUSTOM0 else null
			if src_c0 is PackedFloat32Array and (src_c0 as PackedFloat32Array).size() == n * w_c0:
				c0.append_array(src_c0)
			else:
				var z0 := PackedFloat32Array()
				z0.resize(n * w_c0)
				c0.append_array(z0)
		var nb := xf.basis.inverse().transposed()
		var flip := xf.basis.determinant() < 0.0
		if has.has(Mesh.ARRAY_NORMAL):
			if a[Mesh.ARRAY_NORMAL] != null:
				var src: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
				if absf(absf(xf.basis.determinant()) - 1.0) < 1e-3:
					nrm.append_array(Transform3D(nb, Vector3.ZERO) * src)  # (a rigid basis: lengths kept, one call)
				else:
					for v in src:
						nrm.append((nb * v).normalized())
			else:
				for i in n:
					nrm.append(Vector3.UP)
		if has.has(Mesh.ARRAY_TANGENT):
			if a[Mesh.ARRAY_TANGENT] != null:
				var src: PackedFloat32Array = a[Mesh.ARRAY_TANGENT]
				for i in n:
					var t := (xf.basis * Vector3(src[i * 4], src[i * 4 + 1], src[i * 4 + 2])).normalized()
					tan.append_array([t.x, t.y, t.z, -src[i * 4 + 3] if flip else src[i * 4 + 3]])
			else:
				for i in n:
					tan.append_array([1.0, 0.0, 0.0, 1.0])
		if has.has(Mesh.ARRAY_COLOR):
			if a[Mesh.ARRAY_COLOR] != null:
				col.append_array(a[Mesh.ARRAY_COLOR])
			else:
				for i in n:
					col.append(Color.WHITE)
		if has.has(Mesh.ARRAY_TEX_UV):
			if a[Mesh.ARRAY_TEX_UV] != null:
				uv.append_array(a[Mesh.ARRAY_TEX_UV])
			else:
				uv.resize(uv.size() + n)
		if has.has(Mesh.ARRAY_TEX_UV2):
			if a[Mesh.ARRAY_TEX_UV2] != null:
				uv2.append_array(a[Mesh.ARRAY_TEX_UV2])
			else:
				uv2.resize(uv2.size() + n)
		# (2026-12-07 review: a mirrored offset (det < 0) turns the baked triangles inside out; Godot had drawn the part with
		# its winding flipped for the mirrored transform, so each triangle's order is reversed here to match)
		var src_i: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		if src_i.is_empty():
			src_i.resize(n)
			for i in n:
				src_i[i] = i
		if flip:
			for ti in range(0, src_i.size() - 2, 3):
				idx.append(base + src_i[ti])
				idx.append(base + src_i[ti + 2])
				idx.append(base + src_i[ti + 1])
		else:
			for i in src_i:
				idx.append(base + i)
		if skin:
			for i in n:
				bones.append_array([wk, 0, 0, 0])
				wts.append_array([1.0, 0.0, 0.0, 0.0])
	if pos.is_empty():
		return []
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = pos
	if has.has(Mesh.ARRAY_NORMAL):
		arr[Mesh.ARRAY_NORMAL] = nrm
	if has.has(Mesh.ARRAY_TANGENT):
		arr[Mesh.ARRAY_TANGENT] = tan
	if has.has(Mesh.ARRAY_COLOR):
		arr[Mesh.ARRAY_COLOR] = col
	if has.has(Mesh.ARRAY_TEX_UV):
		arr[Mesh.ARRAY_TEX_UV] = uv
	if has.has(Mesh.ARRAY_TEX_UV2):
		arr[Mesh.ARRAY_TEX_UV2] = uv2
	arr[Mesh.ARRAY_INDEX] = idx
	if has_c0:
		arr[Mesh.ARRAY_CUSTOM0] = c0
	if skin:
		arr[Mesh.ARRAY_BONES] = bones
		arr[Mesh.ARRAY_WEIGHTS] = wts
	return arr


# Car bodies merged (2026-12-07; FM3_BODY_MERGE=0 off, FM3_BMERGE_TOGGLE=1 same-boot A/B): each AI car's rigid opaque
# body parts baked in their place on the car (the offsets the C++ placement applies) into one RenderingServer instance
# per (shadow casting, layers), one surface per material by content, moved with the car each frame. Hiding all AI cars
# within one boot: +5 % median / +11 % mean fps, with no GPU time saved in Godot's profile: their ~70 draws and ~80
# moving instances a car are CPU (culling, the BVH, draw lists). Left as parts: the player's car (in-car views, cockpit),
# wheels, gauges, cockpit parts, lamps (their materials change every frame), see-through materials, parts with children
# or overlays; a car's merge is undone at its first damage or loose part (the damage job deforms the part meshes).
var _bmerge := {}  # car -> {"count": int, "groups": [{"inst": RID, "rep": MeshInstance3D, "mesh": ArrayMesh, "state": Array}], "parts": Array, "xf": Transform3D}
var _bmerge_gen := -1
var _bmerge_off := false  # (FM3_BMERGE_TOGGLE: the parts drawn instead)
var _bmerge_logged := -100000
var _player_merge_on := _ev("FM3_PLAYER_MERGE") != "0"
var _wheel_merge_on := _ev("FM3_WHEEL_MERGE") != "0"  # (the wheels merged too, per wheel: rigid, no skinning)
var _bmerge_pending := false
var _merge_player = -1
var _merge_in_car := false
var _bmerge_gen_count := 0  # (bumped when the merges change: FM3Live's list follows, _bmerge_native_gen)
var _bmerge_native_gen := -1
var _bmerge_init_gen := 0  # (bumped to make every car's groups apply their state again)
var _bmerge_dmg_ms := {}  # car -> msec of its last damage change (_bmerge_blocked)
var _bmerge_recheck_ms := 0  # (when a damaged car's wait ends: the merges looked at again)
var _ab_tag := "wskin"  # (the paired paused pictures' name: wskin or bmerge)
var _opaque_shader := {}  # Shader -> bool


func _body_merge_on() -> bool:
	return _ev("FM3_BODY_MERGE") != "0" and not _bmerge_off


func _bmerge_blocked(car) -> bool:
	# (the player's car merged only outside the in-car view, where its cockpit and its parts' in-car shadow rules apply;
	# FM3_PLAYER_MERGE=0: never)
	# (damage: while its job deforms the parts, and until 2 s after the last change (deformation, a part off); then merged
	# again from the deformed parts. Before 2026-12-07 evening for good, so late in a race no car was merged)
	return (car == _merge_player and not _player_merge_on) or _dmg_job.get("car") == car \
		or Time.get_ticks_msec() - int(_bmerge_dmg_ms.get(car, -100000)) < 4000  # (4 s: cars in repeated contact rebuilt less often)


func _part_material(mi: MeshInstance3D, mesh: Mesh, s: int) -> Material:
	if mi.material_override != null:
		return mi.material_override
	return mi.get_surface_override_material(s) if mi.get_surface_override_material(s) != null else mesh.surface_get_material(s)


func _opaque_material(mat: Material) -> bool:
	if mat == null or mat.next_pass != null:
		return false
	if mat is StandardMaterial3D:
		return (mat as StandardMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED
	if not (mat is ShaderMaterial) or (mat as ShaderMaterial).shader == null:
		return false
	var sh: Shader = (mat as ShaderMaterial).shader
	if not _opaque_shader.has(sh):
		# (Godot's own rule, scene_shader_forward_clustered.h uses_alpha_pass: ALPHA written without a scissor threshold, or with
		# edge antialiasing, a blend mode other than mix, depth_draw_never, a screen / depth texture read -> the transparent pass)
		var c := _shader_code_with_includes(sh.code, 0)
		var alpha_w := RegEx.create_from_string("\\bALPHA\\s*=[^=]").search(c) != null
		var see := (alpha_w and (not c.contains("ALPHA_SCISSOR_THRESHOLD") or c.contains("ALPHA_ANTIALIASING_EDGE"))) \
			or c.contains("blend_add") or c.contains("blend_sub") or c.contains("blend_mul") or c.contains("blend_premul") \
			or c.contains("depth_draw_never") or c.contains("hint_screen_texture") or c.contains("hint_depth_texture") \
			or c.contains("depth_test_disabled")
		_opaque_shader[sh] = not see
	return bool(_opaque_shader[sh])


# A shader's code with its #include files' code appended (for the tests above; not compiled).
func _shader_code_with_includes(code: String, depth: int) -> String:
	var out := code
	if depth > 4:
		return out
	for line in code.split("\n"):
		var l := line.strip_edges()
		if l.begins_with("#include"):
			var path := l.get_slice("\"", 1)
			var inc = load(path) if path != "" and ResourceLoader.exists(path) else null
			if inc is ShaderInclude:
				out += "\n" + _shader_code_with_includes((inc as ShaderInclude).code, depth + 1)
			else:
				out += "\nALPHA"  # (unreadable: treated as see-through)
	return out


func _body_mergeable(part: Array, lamp_mats: Dictionary) -> bool:
	var wheel := int(part[3]) >= 0
	if (wheel and not _wheel_merge_on) or part[7] != null:
		return false
	if not (part[0] is MeshInstance3D) or not is_instance_valid(part[0]):
		return false
	var mi := part[0] as MeshInstance3D
	# (2026-12-07 evening: what is not drawn in this view stays out (the cockpit outside the in-car view, the exterior's
	# own cabin in it), and the mirrors (their materials follow the view))
	if not mi.is_visible_in_tree() or String(mi.name).to_lower().contains("mirror"):
		return false
	var mesh: Mesh = mi.get_meta("fm3_bmerge_mesh") if mi.has_meta("fm3_bmerge_mesh") else mi.mesh
	if mesh == null or mi.has_meta("fm3_wskin_mesh"):
		return false
	# (2026-12-08: nor meshes with blend shapes: the player's first-person arms, posed by the steering every frame
	# (_update_fp_steer). Merged in-car since the morning, their meshes were taken: each frame ~17 set_blend_shape_value
	# errors ("mesh.is_null()", ~1.4 ms a frame of error printing in-car) and arms frozen in one pose)
	if mesh is ArrayMesh and (mesh as ArrayMesh).get_blend_shape_count() > 0:
		return false
	# (a wheel's blur parts fade by instance transparency: the merged instance takes it over, _body_merge_sync)
	var fades := wheel and int(part[4]) >= 0 and int(part[4]) < 2
	if not mi.get_children().is_empty() or mi.material_overlay != null or (mi.transparency > 0.0 and not fades) or mi.has_meta("fm3_hidden"):
		return false
	for s in mesh.get_surface_count():
		var mat := _part_material(mi, mesh, s)
		if lamp_mats.has(mat) or not _opaque_material(mat):
			return false
	return true


func _body_merge_update(all := false) -> void:
	if not _body_merge_on() or _bmerge_swapped:
		return
	_bmerge_pending = false
	var by_car := {}
	var lamps := {}
	for part in _car_parts:
		var car = part[1]
		if _bmerge_blocked(car):
			continue
		if not lamps.has(car):
			var lm := {}
			for e in _light_mats.get(car, []):
				lm[e[0]] = true
				if e[0] is Material and (e[0] as Material).next_pass != null:
					lm[(e[0] as Material).next_pass] = true
			lamps[car] = lm
		if _body_mergeable(part, lamps[car]):
			if not by_car.has(car):
				by_car[car] = []
			by_car[car].append(part)
	if _ev("FM3_BMERGE_LOG") == "1" and _frames - _bmerge_logged > 600:
		# (diagnosis: why parts stay parts)
		_bmerge_logged = _frames
		var why := {}
		for part in _car_parts:
			var car = part[1]
			var r := "ok"
			if car == _live_player:
				r = "player"
			elif _dmg_moved.has(car):
				r = "damage moved"
			elif _dmg_groups.has(car):
				r = "damage groups"
			elif int(part[3]) >= 0 and not _wheel_merge_on:
				r = "wheel"
			elif part[7] != null:
				r = "gauge"
			elif bool(part[5]):
				r = "cockpit"
			elif not (part[0] is MeshInstance3D):
				r = "not a mesh"
			else:
				var mi := part[0] as MeshInstance3D
				var mesh: Mesh = mi.get_meta("fm3_bmerge_mesh") if mi.has_meta("fm3_bmerge_mesh") else mi.mesh
				if mesh == null:
					r = "no mesh"
				elif not mi.get_children().is_empty() or mi.material_overlay != null:
					r = "children / overlay"
				elif mi.transparency > 0.0 or mi.has_meta("fm3_hidden"):
					r = "transparency / hidden"
				else:
					for s_ in mesh.get_surface_count():
						var mat := _part_material(mi, mesh, s_)
						if lamps.has(car) and (lamps[car] as Dictionary).has(mat):
							r = "lamp"
						elif not _opaque_material(mat):
							r = "see-through: " + ((mat as ShaderMaterial).shader.resource_path.get_file() if mat is ShaderMaterial and (mat as ShaderMaterial).shader != null else str(mat))
			why[r] = int(why.get(r, 0)) + 1
		print("world_view: body merge: parts by reason: ", why, ", cars merged ", _bmerge.size())
	for car in _bmerge.keys():
		if not by_car.has(car):
			_body_merge_free(car)
	var built_ := false
	for car in by_car:
		var parts: Array = by_car[car]
		if parts.size() < 2 or (_bmerge.has(car) and int(_bmerge[car]["count"]) == parts.size()):
			continue
		if built_ and not all:
			_bmerge_pending = true  # (one car a frame: ~50 ms each)
			break
		_body_merge_free(car)
		_body_merge_build(car, parts)
		built_ = true


func _body_merge_free(car) -> void:
	if not _bmerge.has(car):
		return
	var s: Dictionary = _bmerge[car]
	for g in s["groups"]:
		RenderingServer.free_rid(g["inst"])
	var wm_: Array = s.get("wm", [])
	for part in s["parts"]:
		var mi = part[0]
		if is_instance_valid(mi) and (mi as Node).has_meta("fm3_bmerge_mesh"):
			(mi as MeshInstance3D).mesh = (mi as Node).get_meta("fm3_bmerge_mesh")
			(mi as Node).remove_meta("fm3_bmerge_mesh")
			# (2026-12-07: placed where the merged instance drew it: while merged the part was not placed, and it showed at
			# its old place (or nowhere) until the placement caught up, a few frames while paused)
			var wk_ := int(part[3])
			if wk_ >= 0 and wk_ < wm_.size():
				(mi as Node3D).global_transform = (wm_[wk_] as Transform3D) * (part[2] as Transform3D)
			elif wk_ < 0 and bool(s.get("placed", false)):
				(mi as Node3D).global_transform = (s["xf"] as Transform3D) * (part[2] as Transform3D)
	_bmerge.erase(car)
	_bmerge_gen_count += 1
	_native_gen = -1  # (the parts back in the native placement)


# (2026-12-08) Built off the main thread: here the parts' surfaces are collected (their arrays from the per-mesh cache,
# materials, keys, offsets); a worker groups them by material content, bakes them (FM3Live.bake_arrays) and makes the
# meshes (as Godot's loader threads make meshes); _body_merge_poll applies the result on the main thread (the instances,
# the parts' meshes taken) unless the car's parts changed meanwhile. One build at a time. On the main thread a build took
# ~20 ms (60-80 before the C++ bake): a hitch at each, ~70 a race with the cars merged again after damage.
var _bmerge_job := {}  # the build running: car, parts, their meshes, the task, the result


func _body_merge_build(car, parts: Array) -> void:
	if not _bmerge_job.is_empty():
		_bmerge_pending = true
		return
	var t0 := Time.get_ticks_usec()
	# (the wheels' hubs first: _wheel_hub reads the parts' meshes once and keeps the result, as for the skins)
	if _wheel_inv.has(car):
		for k_ in 4:
			_wheel_hub(car, k_, Vector3.ZERO)
	for c_ in 3:
		_shadow_proxy_mat(c_)  # (made here, not in the worker)
	var scenario := RID()
	var items := []  # [key, material, arrays, offset, part index]
	var meshes := []
	for pi in parts.size():
		var part: Array = parts[pi]
		var mi := part[0] as MeshInstance3D
		var mesh: Mesh = mi.mesh
		meshes.append(mesh)
		if not scenario.is_valid() and mi.is_inside_tree():
			scenario = mi.get_world_3d().scenario
		var wk_ := int(part[3])
		var kind_ := int(part[4]) if wk_ >= 0 and int(part[4]) >= 0 and int(part[4]) < 2 else -1
		var key := [wk_, kind_, int(mi.cast_shadow), int(mi.layers)]
		for s in mesh.get_surface_count():
			items.append([key, _part_material(mi, mesh, s), _surface_arrays(mesh, s), part[2] as Transform3D, pi])
	if not scenario.is_valid():
		return
	var job := {"car": car, "parts": parts, "meshes": meshes, "items": items, "proxy_on": _sproxy_on, "in_car": _merge_in_car,
		"as_player": car == _merge_player, "scenario": scenario, "t_main": Time.get_ticks_usec() - t0, "res": null}
	job["task"] = WorkerThreadPool.add_task(_body_merge_task.bind(job), false, "fm3 car merge")
	_bmerge_job = job


# The worker: grouped by material content, baked, the meshes made.
func _body_merge_task(job: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	var groups := {}  # key -> {material -> [[arrays, offset, -1], ...]}
	var reps := {}  # key -> part index
	var sigs := {}
	for it in job["items"]:
		var key: Array = it[0]
		if not groups.has(key):
			groups[key] = {}
			reps[key] = it[4]
		var sig := _material_sig(it[1])
		if not sigs.has(sig):
			sigs[sig] = it[1]
		var mat: Material = sigs[sig]
		if not groups[key].has(mat):
			groups[key][mat] = []
		groups[key][mat].append([it[2], it[3], -1])
	var res := []  # [key, role, mesh, rep part index]
	var verts := 0
	var shadow_surfs := 0
	for key in groups:
		var casts := int(key[2]) != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var meshes := {"n": ArrayMesh.new(), "p": ArrayMesh.new()}
		var shadow_parts := {}  # cull mode -> [arrays]
		for mat in groups[key]:
			var arr := _wheel_skin_arrays(groups[key][mat], false)
			if arr.is_empty():
				continue
			# (a shadows-only group, the player's body seen from in-car, is never drawn: no split, it casts as it is)
			var cull := _shadow_proxy_cull(mat) if (bool(job["proxy_on"]) and casts and int(key[2]) != GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY) else -1
			var am: ArrayMesh = meshes["p" if cull >= 0 else "n"]
			var fl_ := _c0_flags(arr)
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, fl_)
			am.surface_set_material(am.get_surface_count() - 1, mat)
			verts += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			if cull >= 0:
				if not shadow_parts.has(cull):
					shadow_parts[cull] = []
				shadow_parts[cull].append(arr)
		for role in ["n", "p"]:
			var am: ArrayMesh = meshes[role]
			if am.get_surface_count() > 0:
				res.append([key, role, am, reps[key]])
		if not shadow_parts.is_empty():
			var sm := ArrayMesh.new()
			for cull in shadow_parts:
				sm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _shadow_proxy_arrays(shadow_parts[cull]))
				sm.surface_set_material(sm.get_surface_count() - 1, _proxy_mats[int(cull)])
			shadow_surfs += sm.get_surface_count()
			res.append([key, "s", sm, reps[key]])
	job["verts"] = verts
	job["shadow_surfs"] = shadow_surfs
	job["t_task"] = Time.get_ticks_usec() - t0
	job["res"] = res


# Each frame: a finished build applied on the main thread, unless the car's parts changed while it ran (then built
# again from the parts as they are).
func _body_merge_poll() -> void:
	if _bmerge_job.is_empty() or not WorkerThreadPool.is_task_completed(int(_bmerge_job["task"])):
		return
	var job := _bmerge_job
	_bmerge_job = {}
	WorkerThreadPool.wait_for_task_completion(int(job["task"]))
	var t0 := Time.get_ticks_usec()
	var car = job["car"]
	var parts: Array = job["parts"]
	var ok: bool = job["res"] != null and not _bmerge_blocked(car) and _body_merge_on() and not _bmerge_swapped and not _bmerge.has(car)
	if ok:
		for pi in parts.size():
			var mi = parts[pi][0]
			if not is_instance_valid(mi) or (mi as MeshInstance3D).mesh != job["meshes"][pi] or not (mi as Node3D).is_visible_in_tree():
				ok = false
				break
	if not ok:
		_bmerge_pending = true
		return
	var scenario: RID = job["scenario"]
	var out := {"count": parts.size(), "groups": [], "parts": parts, "xf": Transform3D(), "in_car": job["in_car"], "as_player": job["as_player"]}
	var surfs := 0
	for r in job["res"]:
		var key: Array = r[0]
		var am: ArrayMesh = r[2]
		var inst := RenderingServer.instance_create2(am.get_rid(), scenario)
		RenderingServer.instance_set_visible(inst, false)  # (shown by the first sync, in its place)
		if _car_inv.has(job["car"]) and _ev("FM3_PRT_REST") != "0":
			# (the car's own axes in the merged vertices: the cockpit's vertex light is in car space, fm3_cockpit_prt.gdshader)
			var q_ := (_car_inv[job["car"]] as Transform3D).affine_inverse().basis.get_rotation_quaternion()
			RenderingServer.instance_geometry_set_shader_parameter(inst, &"prt_rest", Vector4(q_.x, q_.y, q_.z, q_.w))
		out["groups"].append({"inst": inst, "rep": parts[int(r[3])][0], "mesh": am, "state": [], "wk": int(key[0]), "kind": int(key[1]),
			"role": r[1], "cast_base": int(key[2]), "layers": int(key[3])})
		if r[1] != "s":
			surfs += am.get_surface_count()
	_bmerge[car] = out
	_bmerge_gen_count += 1
	for part in parts:
		var mi := part[0] as MeshInstance3D
		mi.set_meta("fm3_bmerge_mesh", mi.mesh)
		mi.mesh = null
	_native_gen = -1
	print("world_view: body merge %08X: %d parts -> %d instance(s), %d surfaces (shadows: %d proxy surfaces), %d vertices (main %d + %d ms, worker %d ms)" % [
		car, parts.size(), out["groups"].size(), surfs, int(job["shadow_surfs"]), int(job["verts"]), int(job["t_main"]) / 1000,
		(Time.get_ticks_usec() - t0) / 1000, int(job["t_task"]) / 1000])


# Shadow proxies (2026-12-07; FM3_SHADOW_PROXY=0 off): a merged group's opaque surfaces cast through one depth-only
# surface per cull mode (Godot's shadow pass draws each surface of each caster in every cascade it falls in, ~340 draws a
# frame); exact where the material neither moves vertices nor cuts out (its depth is its triangles', the normals kept for
# the normal bias, its cull mode kept). Returns the cull mode (BaseMaterial3D.CullMode) or -1: the surface casts itself.
var _proxy_cull_cache := {}  # Shader -> int (cull mode, -1 moves vertices or cuts out); per material: alpha_cut
var _proxy_mats := {}  # cull mode -> ShaderMaterial
var _sproxy_on := _ev("FM3_SHADOW_PROXY") != "0"  # (FM3_SPROXY_TOGGLE flips it)


func _shadow_proxy_cull(mat: Material) -> int:
	if mat is StandardMaterial3D:
		var sm3 := mat as StandardMaterial3D
		if sm3.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED or sm3.grow or sm3.use_point_size or sm3.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED:
			return -1
		return int(sm3.cull_mode)
	if not (mat is ShaderMaterial) or (mat as ShaderMaterial).shader == null:
		return -1
	var sh: Shader = (mat as ShaderMaterial).shader
	if not _proxy_cull_cache.has(sh):
		var c := _shader_code_with_includes(sh.code, 0)
		var moves_ := RegEx.create_from_string("\\b(VERTEX|POSITION)\\s*[-+*/]?=[^=]").search(c) != null or c.contains("discard")
		var alpha_w := RegEx.create_from_string("\\bALPHA\\s*=[^=]").search(c) != null
		var cull_ := 2 if c.contains("cull_disabled") else (1 if c.contains("cull_front") else 0)
		_proxy_cull_cache[sh] = [-1 if moves_ else cull_, alpha_w]
	var e: Array = _proxy_cull_cache[sh]
	if int(e[0]) < 0:
		return -1
	if bool(e[1]):
		# (writes ALPHA: exact only where it does not cut out, the car shaders' alpha_cut < 0)
		var ac = (mat as ShaderMaterial).get_shader_parameter("alpha_cut")
		if ac == null or float(ac) >= 0.0:
			return -1
	return int(e[0])


func _shadow_proxy_mat(cull: int) -> ShaderMaterial:
	if not _proxy_mats.has(cull):
		var sh := Shader.new()
		sh.code = "shader_type spatial;\nrender_mode unshaded, %s;\nvoid fragment() {\n\tALBEDO = vec3(0.0);\n}\n" % ["cull_back", "cull_front", "cull_disabled"][clampi(cull, 0, 2)]
		var m := ShaderMaterial.new()
		m.shader = sh
		_proxy_mats[cull] = m
	return _proxy_mats[cull]


# A mesh's surface arrays, kept on the mesh (2026-12-08): surface_get_arrays reads the mesh back from the GPU (a stall: the
# damage, debris and cut code read every part's mesh this way, frames of 100-1000 ms in a race with contact),
# and the merges are built again after every damage change; a damaged or cut part gets a new mesh, so the copy follows.
# The caller gets the kept arrays themselves: read only; duplicate() before changing anything in them.
static func _surface_arrays(mesh: Mesh, s: int) -> Array:
	var c: Array = mesh.get_meta("fm3_sa", []) if mesh.has_meta("fm3_sa") else []
	if c.size() != mesh.get_surface_count():
		c = []
		for i in mesh.get_surface_count():
			c.append(mesh.surface_get_arrays(i))
		mesh.set_meta("fm3_sa", c)
	return c[s]


# The proxy's surface: the surfaces' positions, normals and triangles, one after another.
func _shadow_proxy_arrays(arrs: Array) -> Array:
	var nat_ = _fm3_live()
	if nat_ != null and nat_.has_method("bake_arrays"):
		var items := []
		for a in arrs:
			var b := []
			b.resize(Mesh.ARRAY_MAX)
			b[Mesh.ARRAY_VERTEX] = a[Mesh.ARRAY_VERTEX]
			b[Mesh.ARRAY_NORMAL] = a[Mesh.ARRAY_NORMAL]
			b[Mesh.ARRAY_INDEX] = a[Mesh.ARRAY_INDEX]
			items.append([b, Transform3D(), -1])
		var out_ = nat_.call("bake_arrays", items, false)
		if out_ is Array and not (out_ as Array).is_empty():
			if (out_ as Array)[Mesh.ARRAY_NORMAL] == null:
				var nn := PackedVector3Array()
				nn.resize(((out_ as Array)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size())
				nn.fill(Vector3.UP)
				(out_ as Array)[Mesh.ARRAY_NORMAL] = nn
			return out_
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var idx := PackedInt32Array()
	for a in arrs:
		var base := pos.size()
		var p_: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		pos.append_array(p_)
		if a[Mesh.ARRAY_NORMAL] != null:
			nrm.append_array(a[Mesh.ARRAY_NORMAL])
		else:
			for i in p_.size():
				nrm.append(Vector3.UP)
		var ix: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		for i in ix:
			idx.append(base + i)
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = pos
	out[Mesh.ARRAY_NORMAL] = nrm
	out[Mesh.ARRAY_INDEX] = idx
	return out


# FM3_BMERGE_TOGGLE: the parts drawn (swapped = true: their meshes back, the merged instances hidden) or the merge.
var _bmerge_swapped := false


func _body_merge_swap(parts_drawn: bool) -> void:
	_bmerge_swapped = parts_drawn
	_bmerge_gen_count += 1
	_bmerge_init_gen += 1
	for car in _bmerge:
		var s: Dictionary = _bmerge[car]
		var wm_: Array = s.get("wm", [])
		s.erase("shade")
		for g in s["groups"]:
			g["state"] = []
			g["init"] = false
			if parts_drawn:
				RenderingServer.instance_set_visible(g["inst"], false)
		for part in s["parts"]:
			var mi = part[0]
			if not is_instance_valid(mi) or not (mi as Node).has_meta("fm3_bmerge_mesh"):
				continue
			if parts_drawn:
				(mi as MeshInstance3D).mesh = (mi as Node).get_meta("fm3_bmerge_mesh")
				var wk_ := int(part[3])
				if wk_ >= 0 and wk_ < wm_.size():
					(mi as Node3D).global_transform = (wm_[wk_] as Transform3D) * (part[2] as Transform3D)
				elif wk_ < 0 and bool(s.get("placed", false)):
					(mi as Node3D).global_transform = (s["xf"] as Transform3D) * (part[2] as Transform3D)
			else:
				(mi as MeshInstance3D).mesh = null
	_native_gen = -1


# Each frame, after the parts' placement: each merged car's instances at the car's move, their state from a part each.
func _body_merge_sync(moves: Dictionary, wmoves: Dictionary = {}) -> void:
	# (2026-12-07 evening: ~20 groups a car with the wheels and proxies: their transforms placed in C++ (FM3Live.place_merged,
	# the list handed over when the merges change); the groups' visibility, shadows and fade set only when their car's
	# state changes (visible, placed, the blur fade, track_shade). Per group a frame in GDScript cost ~0.2 ms.)
	var fade_hide := OS.get_environment("FM3_FADE_HIDE") != "0"
	var native_ = _fm3_live()
	if native_ != null and not native_.has_method("place_merged"):
		native_ = null
	for car in _bmerge.keys():
		if _bmerge_blocked(car) or not _body_merge_on():
			_body_merge_free(car)
			continue
		var s: Dictionary = _bmerge[car]
		if _bmerge_swapped:
			continue
		# (this frame's moves first: an undo below puts the parts there, not a frame behind)
		if moves.has(car):
			s["xf"] = moves[car]
			s["placed"] = true
		var wm0 = _spun[car] if _spun.has(car) else wmoves.get(car)
		if wm0 != null:
			s["wm"] = wm0
		var is_player: bool = car == _merge_player
		if is_player != bool(s.get("as_player", false)) or (is_player and bool(s.get("in_car", false)) != _merge_in_car):
			_body_merge_free(car)  # (the player or the view changed: the parts' visibility and shadows with it; built again)
			_bmerge_pending = true
			continue
		var groups: Array = s["groups"]
		if groups.is_empty():
			continue
		var rep0 = groups[0]["rep"]
		if not is_instance_valid(rep0):
			continue
		if moves.has(car):
			s["xf"] = moves[car]
			s["placed"] = true
		# (the wheels: their moves as the parts got them, spun in stage B)
		var wm = _spun[car] if _spun.has(car) else wmoves.get(car)
		if wm != null:
			s["wm"] = wm
		var wm_: Array = s.get("wm", [])
		if native_ == null:
			for g in groups:
				var wk_: int = g["wk"]
				if wk_ < 0:
					if s.has("xf"):
						RenderingServer.instance_set_transform(g["inst"], s["xf"])
				elif wk_ < wm_.size():
					RenderingServer.instance_set_transform(g["inst"], wm_[wk_])
		var blur := _blur_test if _blur_test >= 0.0 else smoothstep(4.0, 14.0, float(_car_speed.get(car, 0.0)))
		var car_vis := (rep0 as Node3D).is_visible_in_tree()
		var shade = (rep0 as GeometryInstance3D).get_instance_shader_parameter(&"track_shade")
		var ckey := [car_vis, bool(s.get("placed", false)), wm_.size(), blur, shade, fade_hide, _bmerge_init_gen]
		if ckey == s.get("ckey"):
			continue
		s["ckey"] = ckey
		var shade_new: bool = shade != s.get("shade")
		s["shade"] = shade
		for g in groups:
			var inst: RID = g["inst"]
			var wk: int = g["wk"]
			var placed: bool = bool(s.get("placed", false)) if wk < 0 else wk < wm_.size()
			var kind: int = g["kind"]
			var role: String = g["role"]
			var cast: int = g["cast_base"]
			var tr := 0.0 if (kind < 0 or role == "s") else ((1.0 - blur) if kind == 1 else blur)
			var vis := car_vis and placed
			if role == "s":
				# (the shadow proxy: the group's opaque surfaces' depth in one draw, whatever their fade)
				if cast == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
					vis = false
				else:
					cast = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
			elif role == "p":
				# (drawn only: its shadow is the proxy's; faded out: nothing left to draw)
				cast = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				if fade_hide and tr >= 0.999:
					vis = false
			elif fade_hide and tr >= 0.999:
				# (faded out: shadows only, the picture unchanged; hidden if it casts none)
				if cast == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
					vis = false
				else:
					cast = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
			var init: bool = g.get("init", false)
			if not init:
				g["init"] = true
				RenderingServer.instance_set_layer_mask(inst, int(g["layers"]))
			if not init or vis != bool(g.get("sv", false)):
				g["sv"] = vis
				RenderingServer.instance_set_visible(inst, vis)
			if not init or cast != int(g.get("sc", -9)):
				g["sc"] = cast
				RenderingServer.instance_geometry_set_cast_shadows_setting(inst, cast)
			if not init or tr != float(g.get("st", -1.0)):
				g["st"] = tr
				RenderingServer.instance_geometry_set_transparency(inst, tr)
			if (not init or shade_new) and shade != null:
				RenderingServer.instance_geometry_set_shader_parameter(inst, &"track_shade", shade)
	if native_ != null:
		if _bmerge_native_gen != _bmerge_gen_count:
			_bmerge_native_gen = _bmerge_gen_count
			var cs := PackedInt64Array()
			var is_ := []
			var ws := PackedInt32Array()
			if not _bmerge_swapped:
				for car in _bmerge:
					for g in _bmerge[car]["groups"]:
						cs.append(int(car))
						is_.append(g["inst"])
						ws.append(int(g["wk"]))
			native_.call("set_merged", cs, is_, ws)
		var wm_eff := wmoves
		if not _spun.is_empty():
			wm_eff = wmoves.duplicate()
			for c_ in _spun:
				wm_eff[c_] = _spun[c_]
		native_.call("place_merged", moves, wm_eff)


# GPU attribution (diagnostic, 2026-12-07; FM3_GPUATTR_TOGGLE=1 with FM3_GODOT_PRE=--gpu-profile): every other 5 s one
# group of meshes is hidden (by shader; "wskin" = the wheel skins), in between none: the GPU profile's passes per group.
# Changes the picture: measurement only.
var _gpuattr_groups: Array = []  # [label, [MeshInstance3D]]
var _gpuattr_i := -1  # index into the groups of the period now hidden (-1: none)
var _gpuattr_next := 0
var _wsk_diag_hide := false
var _carhide := false
var _shadowoff := false
var _shadowoff_lights: Array = []


func _gpuattr_tick() -> void:
	if _gpuattr_groups.is_empty() and not (_race_started and _car_attached and not _cars_pending()):
		return  # (the cars first: groups made before they load leave them out)
	if _gpuattr_groups.is_empty():
		var by := {}
		var stack: Array = [root]
		while not stack.is_empty():
			var n: Node = stack.pop_back()
			for c in n.get_children():
				stack.append(c)
			if not (n is MeshInstance3D) or (n as MeshInstance3D).mesh == null:
				continue
			var mi := n as MeshInstance3D
			var m: Material = mi.material_override if mi.material_override != null else mi.get_active_material(0)
			var k := "none"
			if m is ShaderMaterial and (m as ShaderMaterial).shader != null:
				k = _shader_base((m as ShaderMaterial).shader).resource_path.get_file().get_basename()
			elif m != null:
				k = m.get_class()
			if not by.has(k):
				by[k] = []
			by[k].append(mi)
		var keys := by.keys()
		keys.sort_custom(func(a, b): return (by[a] as Array).size() > (by[b] as Array).size())
		_gpuattr_groups.append(["wskin", []])
		_gpuattr_groups.append(["bmerge", []])
		for k in keys:
			_gpuattr_groups.append([k, by[k]])
		print("world_view: gpuattr: %d groups: %s" % [_gpuattr_groups.size(), ", ".join(keys.map(func(k): return "%s %d" % [k, (by[k] as Array).size()]))])
	if _race_running() and _gpuattr_i < 0:
		return  # (2026-12-07: cycled only over a paused, frozen frame: in a moving race the groups' deltas drowned in noise)
	# (the period just logged)
	var label: String = "none" if _gpuattr_i < 0 else str(_gpuattr_groups[_gpuattr_i][0])
	print("world_view: fps log: gpuattr mode %s" % label)
	# restore, then the next period's group
	if _gpuattr_i >= 0:
		if _gpuattr_i == 0:
			_wsk_diag_hide = false
			for car in _wskins:
				for g in _wskins[car]["groups"]:
					g["state"] = []
		if str(_gpuattr_groups[_gpuattr_i][0]) == "bmerge":
			for car in _bmerge:
				for g in _bmerge[car]["groups"]:
					g["state"] = []  # (the next sync shows them again)
					g["init"] = false
			_bmerge_init_gen += 1
		for mi in _gpuattr_groups[_gpuattr_i][1]:
			if is_instance_valid(mi) and not _pvs_hidden.has(mi):
				RenderingServer.instance_set_visible((mi as MeshInstance3D).get_instance(), (mi as MeshInstance3D).is_visible_in_tree())
		_gpuattr_i = -1
	else:
		_gpuattr_i = _gpuattr_next
		_gpuattr_next = (_gpuattr_next + 1) % _gpuattr_groups.size()
		if _gpuattr_i == 0:
			_wsk_diag_hide = true
			for car in _wskins:
				for g in _wskins[car]["groups"]:
					RenderingServer.instance_set_visible(g["inst"], false)
		if str(_gpuattr_groups[_gpuattr_i][0]) == "bmerge":
			for car in _bmerge:
				for g in _bmerge[car]["groups"]:
					RenderingServer.instance_set_visible(g["inst"], false)
		for mi in _gpuattr_groups[_gpuattr_i][1]:
			if is_instance_valid(mi):
				RenderingServer.instance_set_visible((mi as MeshInstance3D).get_instance(), false)


# Each frame: the bones (the wheels' moves, spun as the parts were) and each group's per-instance state from its part.
func _wheel_skins_sync(wmoves: Dictionary) -> void:
	if _wskins.is_empty() or _wskin_off or _wsk_diag_hide:
		return
	for car in _wskins:
		var s: Dictionary = _wskins[car]
		var wm = _spun[car] if _spun.has(car) else wmoves.get(car)
		if wm != null:
			for k in mini(4, (wm as Array).size()):
				RenderingServer.skeleton_bone_set_transform(s["skel"], k, wm[k])
		var blur := _blur_test if _blur_test >= 0.0 else smoothstep(4.0, 14.0, float(_car_speed.get(car, 0.0)))
		for g in s["groups"]:
			var rep = g["rep"]
			if not is_instance_valid(rep):
				continue
			var mi := rep as MeshInstance3D
			var kind: int = g["kind"]
			var tr := (1.0 - blur) if kind == 1 else (blur if kind == 0 else 0.0)
			var st := [mi.is_visible_in_tree(), int(mi.cast_shadow), int(mi.layers), mi.get_instance_shader_parameter(&"track_shade"), tr]
			if st == g["state"]:
				continue
			var inst: RID = g["inst"]
			RenderingServer.instance_set_visible(inst, st[0])
			RenderingServer.instance_geometry_set_cast_shadows_setting(inst, st[1])
			RenderingServer.instance_set_layer_mask(inst, st[2])
			if st[3] != null:
				RenderingServer.instance_geometry_set_shader_parameter(inst, &"track_shade", st[3])
			RenderingServer.instance_geometry_set_transparency(inst, st[4])
			g["state"] = st


# FM3_WSKIN_TOGGLE: the skins on (the parts' meshes taken) or off (the parts' meshes back, the skins hidden).
func _wheel_skins_enable(on: bool) -> void:
	_wskin_off = not on
	for part in _car_parts:
		var mi = part[0]
		if not is_instance_valid(mi) or not (mi as Node).has_meta("fm3_wskin_mesh") or not _wskins.has(part[1]):
			continue
		(mi as MeshInstance3D).mesh = null if on else (mi as Node).get_meta("fm3_wskin_mesh")
	for car in _wskins:
		for g in _wskins[car]["groups"]:
			g["state"] = []
			if not on:
				RenderingServer.instance_set_visible(g["inst"], false)
	_native_gen = -1  # (the native list again: the parts in or out)


# A material's content: its class, shader and every stored property / shader parameter (resources by their RID), so
# equal copies compare equal (_wheel_skin_build).
static var _sig_unames := {}  # Shader -> PackedStringArray of its uniform names (_material_sig)


static func _material_sig(m: Material) -> String:
	if m == null:
		return "null"
	var parts := [m.get_class()]
	if m is ShaderMaterial:
		var sm := m as ShaderMaterial
		parts.append(str(sm.shader.get_rid()) if sm.shader != null else "-")
		if sm.shader != null:
			# (2026-12-08: the uniform names kept per shader: get_shader_uniform_list builds its whole list of dictionaries at
			# every call, most of a merge build's 10-14 ms of grouping)
			var names_: PackedStringArray = _sig_unames.get(sm.shader, PackedStringArray())
			if not _sig_unames.has(sm.shader):
				for u in sm.shader.get_shader_uniform_list():
					names_.append(String(u["name"]))
				_sig_unames[sm.shader] = names_
			for un in names_:
				var v = sm.get_shader_parameter(un)
				parts.append("%s=%s" % [un, str(v.get_rid()) if v is Resource else str(v)])
	else:
		for pr in m.get_property_list():
			if (int(pr["usage"]) & PROPERTY_USAGE_STORAGE) == 0 or String(pr["name"]).begins_with("resource_"):
				continue
			var v = m.get(pr["name"])
			parts.append("%s=%s" % [pr["name"], str(v.get_rid()) if v is Resource else str(v)])
	parts.append("next[" + _material_sig(m.next_pass) + "]" if m.next_pass != null else "-")
	parts.append(str(m.render_priority))
	return "|".join(parts)


# The three screens side by side from their viewports (before the window's canvas: the exposure pass and the HUD left
# out); the window's picture when there are no screens. (In the one-window mode the window's own picture reads empty.)
func _screens_picture() -> Image:
	if _screens.is_empty():
		return _root_picture()
	var out := Image.create(_screen_size.x * 3, _screen_size.y, false, Image.FORMAT_RGBA8)
	for k in 3:
		var im: Image = _screens[k]["viewport"].get_texture().get_image()
		if im == null:
			continue
		im.convert(Image.FORMAT_RGBA8)
		out.blit_rect(im, Rect2i(Vector2i.ZERO, _screen_size), Vector2i(_screen_size.x * k, 0))
	return out
