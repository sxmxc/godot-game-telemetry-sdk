extends Node


func _ready() -> void:
	var state: Dictionary = GameTelemetrySDK.get_status()
	if not OS.has_feature("telemetry_fixture") or not state.configured or not state.enabled \
			or not FileAccess.file_exists("res://settings/selected.cfg") \
			or FileAccess.file_exists("res://settings/base.cfg") \
			or FileAccess.file_exists("res://addons/game_telemetry_sdk/telemetry.cfg.example"):
		printerr("Exported configuration or inclusion check failed: ", state)
		get_tree().quit(1)
		return
	if not GameTelemetrySDK.track("exported_config") or not await GameTelemetrySDK.flush_and_wait(5.0):
		printerr("Exported request failed: ", GameTelemetrySDK.get_status())
		get_tree().quit(1)
		return
	print("Exported application loaded its selected res:// configuration and delivered to the fixture.")
	get_tree().quit()

