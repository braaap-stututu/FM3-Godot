extends SceneTree
func _init() -> void:
	print("USERDIR ", OS.get_user_data_dir(), " booth exists: ", FileAccess.file_exists("user://booth/HON_CRXsi_91.json"))
	quit(0)
