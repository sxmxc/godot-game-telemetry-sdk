extends SceneTree

const Event = preload("res://addons/game_telemetry_sdk/telemetry_event.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var endpoint := OS.get_environment("TELEMETRY_ENDPOINT")
	var project := OS.get_environment("TELEMETRY_PROJECT")
	var key := OS.get_environment("TELEMETRY_INGESTION_KEY")
	if endpoint.is_empty() or project.is_empty() or key.is_empty():
		print("Live ingestion skipped: supply the endpoint, disposable project identifier, and key.")
		quit(2)
		return
	var sdk := root.get_node("GameTelemetrySDK")
	if not sdk.configure({
		"endpoint": endpoint, "project_identifier": project, "ingestion_key": key,
		"enabled": true, "anonymous_identity": false, "persistence_enabled": false,
		"environment": "testing", "source": "simulation",
	}):
		printerr("Live ingestion configuration failed: ", sdk.get_status().last_rejection)
		quit(1)
		return
	if not sdk.get_status().consent:
		printerr("Live ingestion needs an isolated Godot user-data directory with collection allowed.")
		quit(1)
		return
	# This probe deliberately constructs one minimal historical event. The public track API timestamps occurrence now.
	var historical := {
		"event_id": Event.uuid(), "event_name": "sdk.integration.minimal", "timestamp": "1970-01-01T00:00:00Z",
	}
	var wire := JSON.stringify(historical)
	sdk._queue.add(sdk._owner, Time.get_unix_time_from_system(), wire, wire.to_utf8_buffer().size())
	sdk.start_run("sdk-live-" + Event.uuid())
	sdk.set_player_id("sdk-integration-fixture")
	var tracked: bool = sdk.track("sdk.integration.typed", {
		"nested": {"integers": [-(9223372036854775807) - 1, 9007199254740993, 9223372036854775807],
			"floats": [1.0, 1.2345678901234567], "observed": true, "nullable": null, "label": "é🪼"},
	})
	var first: Array = sdk._queue.snapshot()
	if not tracked or not await sdk.flush_and_wait(45.0):
		_fail(sdk)
		return
	# Resubmit the exact bytes in a reconstructed smaller batch to exercise duplicate receipts.
	var repeated: Array = first[0]
	sdk._queue.add(repeated[0], repeated[1], repeated[2], repeated[2].to_utf8_buffer().size())
	if not await sdk.flush_and_wait(45.0):
		_fail(sdk)
		return
	print("Live backend returned matching receipts for a mixed batch and its reconstructed duplicate.")
	quit()


func _fail(sdk: Node) -> void:
	var status: Dictionary = sdk.get_status()
	printerr("Live ingestion did not drain: ", status.last_delivery, " HTTP ", status.last_http_status)
	quit(1)

