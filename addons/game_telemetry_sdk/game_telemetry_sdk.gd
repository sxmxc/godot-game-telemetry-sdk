@tool
extends EditorPlugin

const Config = preload("res://addons/game_telemetry_sdk/telemetry_config.gd")
const AUTOLOAD := "autoload/GameTelemetrySDK"
const SCRIPT := "res://addons/game_telemetry_sdk/telemetry.gd"


func _enter_tree() -> void:
	_register_setting()
	if _owns_autoload():
		_create_config()


func _enable_plugin() -> void:
	_register_setting()
	if ProjectSettings.has_setting(AUTOLOAD):
		if not _owns_autoload():
			push_warning("Game Telemetry SDK: the GameTelemetrySDK autoload name is already in use.")
			return
	else:
		add_autoload_singleton("GameTelemetrySDK", SCRIPT)
	_create_config()


func _disable_plugin() -> void:
	if _owns_autoload():
		remove_autoload_singleton("GameTelemetrySDK")


func _owns_autoload() -> bool:
	var registered: Variant = ProjectSettings.get_setting(AUTOLOAD, "")
	return registered == "*" + SCRIPT or registered == "*" + ResourceUID.path_to_uid(SCRIPT)


func _register_setting() -> void:
	if not ProjectSettings.has_setting(Config.PATH_SETTING):
		ProjectSettings.set_setting(Config.PATH_SETTING, Config.DEFAULT_PATH)
	ProjectSettings.set_initial_value(Config.PATH_SETTING, Config.DEFAULT_PATH)
	ProjectSettings.add_property_info({
		"name": Config.PATH_SETTING, "type": TYPE_STRING,
		"hint": PROPERTY_HINT_FILE, "hint_string": "*.cfg",
	})


func _create_config() -> void:
	var path: Variant = ProjectSettings.get_setting(Config.PATH_SETTING)
	if path is not String or not path.begins_with("res://") or path.contains("\\") \
			or path.trim_prefix("res://").contains(":") \
			or ".." in path.trim_prefix("res://").split("/") or not path.ends_with(".cfg"):
		push_warning("Game Telemetry SDK: create the selected .cfg manually. Automatic creation requires a project-relative .cfg path.")
		return
	if FileAccess.file_exists(path):
		return
	var root := ProjectSettings.globalize_path("res://").simplify_path().trim_suffix("/")
	var parent: String = path.get_base_dir()
	var absolute := ProjectSettings.globalize_path(parent).simplify_path().trim_suffix("/")
	if absolute != root and not absolute.begins_with(root + "/"):
		push_warning("Game Telemetry SDK: automatic .cfg creation requires a path inside the project.")
		return
	# Refuse to write through a directory link, even if the configured path is lexically inside res://.
	var relative := absolute.trim_prefix(root).trim_prefix("/")
	var directory := DirAccess.open("res://")
	for part in relative.split("/", false):
		if directory == null or directory.is_link(part) or directory.change_dir(part) != OK:
			push_warning("Game Telemetry SDK: the selected .cfg parent must already exist inside the project.")
			return
	if directory == null or directory.is_link(path.get_file()):
		push_warning("Game Telemetry SDK: could not safely create the selected .cfg.")
		return
	var template := FileAccess.open(Config.DEFAULT_PATH + ".example", FileAccess.READ)
	var output := FileAccess.open(path, FileAccess.WRITE) if template != null else null
	if output == null or not output.store_string(template.get_as_text()):
		push_warning("Game Telemetry SDK: could not create the selected .cfg.")
