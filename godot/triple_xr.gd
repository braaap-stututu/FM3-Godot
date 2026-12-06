# triple_xr.gd (2026-12-06, the user's 360 Hz triple goal): the three triple screens rendered in ONE multiview pass.
#
# Godot's XR path renders several views of one camera in a single pass: one combined cull, one draw-list recording,
# each view its own layer of a texture array. This interface hands it the triple screens as its views: each view's
# transform and projection are read from that screen's own Camera3D (triple_cameras.gd sets them as before), so the
# views are exactly the screens'. Needs our Godot build (godot-4.7.2-src: MAX_RENDER_VIEWS raised to 4 and an N-view
# combined camera in RendererSceneRender::CameraData::set_multiview_camera). world_view.gd FM3_MULTIVIEW=1.
extends XRInterfaceExtension

var cams: Array = []  # the screens' Camera3Ds, left to right
var size := Vector2(2560, 1440)  # one view's size
var _ok := false


func _get_name() -> StringName:
	return &"FM3Triple"


func _get_capabilities() -> int:
	return XRInterface.XR_STEREO  # (several views; nothing else)


func _initialize() -> bool:
	_ok = true
	return true


func _is_initialized() -> bool:
	return _ok


func _uninitialize() -> void:
	_ok = false


func _get_tracking_status() -> XRInterface.TrackingStatus:
	return XRInterface.XR_NORMAL_TRACKING


func _get_render_target_size() -> Vector2:
	return size


func _get_view_count() -> int:
	return cams.size()


func _get_camera_transform() -> Transform3D:
	return (cams[cams.size() / 2] as Camera3D).global_transform if not cams.is_empty() else Transform3D()


func _get_transform_for_view(view: int, _cam_transform: Transform3D) -> Transform3D:
	return (cams[view] as Camera3D).global_transform


func _get_projection_for_view(view: int, _aspect: float, _z_near: float, _z_far: float) -> PackedFloat64Array:
	var p: Projection = (cams[view] as Camera3D).get_camera_projection()
	var a := PackedFloat64Array()
	for c in 4:
		var col: Vector4 = p[c]
		a.append_array([col.x, col.y, col.z, col.w])  # (column by column: XRInterfaceExtension copies them as the columns)
	return a
