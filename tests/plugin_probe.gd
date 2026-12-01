@tool
extends EditorPlugin

const PATH_SETTING := "GameTelemetrySDK/config/path"
const AUTOLOAD := "autoload/GameTelemetrySDK"
const DEFAULT := "res://addons/game_telemetry_sdk/telemetry.cfg"
const SCRIPT := "res://addons/game_telemetry_sdk/telemetry.gd"

var _failed := false


func _enter_tree() -> void:
	call_deferred("_probe")


func _probe() -> void:
	await get_tree().create_timer(0.25).timeout
	while EditorInterface.get_resource_filesystem().is_scanning():
		await get_tree().create_timer(0.05).timeout
	_check(not ProjectSettings.has_setting(AUTOLOAD), "clean initial project")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", true)
	_check(ProjectSettings.get_setting(AUTOLOAD, "") == "*" + ResourceUID.path_to_uid(SCRIPT), "registered owned autoload")
	_check(ProjectSettings.get_setting(PATH_SETTING, "") == DEFAULT, "registered config path")
	_check(FileAccess.file_exists(DEFAULT), "generated default configuration")
	var generated := FileAccess.get_file_as_string(DEFAULT)
	_check(generated.contains("enabled=false") and generated.contains('ingestion_key=""'), "default is blank and disabled")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", false)
	_check(not ProjectSettings.has_setting(AUTOLOAD), "removed owned autoload")
	_check(FileAccess.get_file_as_string(DEFAULT) == generated, "disable preserved configuration")
	ProjectSettings.set_setting(PATH_SETTING, "res://settings/existing.cfg")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", true)
	_check(FileAccess.get_file_as_string("res://settings/existing.cfg") == "# unchanged\n", "preserved custom file")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", false)
	ProjectSettings.set_setting(PATH_SETTING, "res://settings/new.cfg")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", true)
	_check(FileAccess.get_file_as_string("res://settings/new.cfg") == generated, "created selected custom file")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", false)
	add_autoload_singleton("GameTelemetrySDK", "res://unrelated.gd")
	var unrelated := "*" + ResourceUID.path_to_uid("res://unrelated.gd")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", true)
	_check(ProjectSettings.get_setting(AUTOLOAD, "") == unrelated, "did not overwrite unrelated autoload")
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", false)
	_check(ProjectSettings.get_setting(AUTOLOAD, "") == unrelated, "did not remove unrelated autoload")
	_check(ProjectSettings.get_setting(PATH_SETTING, "") == "res://settings/new.cfg", "preserved custom path")
	_check(ProjectSettings.get_setting("application/config/version", "") == "fixture", "preserved unrelated settings")
	remove_autoload_singleton("GameTelemetrySDK")
	ProjectSettings.set_setting(PATH_SETTING, DEFAULT)
	EditorInterface.set_plugin_enabled("game_telemetry_sdk", true)
	ProjectSettings.save()
	if not _failed:
		print("Clean-project plugin activation, configuration, disable, and autoload conflict checks passed.")
	get_tree().quit(int(_failed))


func _check(condition: bool, label: String) -> void:
	if not condition:
		printerr("Plugin probe failed: ", label)
		_failed = true

