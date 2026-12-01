extends SceneTree

var _sdk: Node
var _failed := false


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_sdk = root.get_node("GameTelemetrySDK")
	var mode := OS.get_cmdline_user_args()[0]
	var endpoint := OS.get_environment("TELEMETRY_TEST_HTTP")
	var before: Dictionary = _sdk.get_status()
	if mode == "lock_contender":
		var config := {"endpoint": endpoint, "project_identifier": "process-fixture",
			"ingestion_key": "fixture-test-key", "enabled": true}
		_check(not _sdk.configure(config) and _sdk.get_status().storage_error == "storage_in_use",
			"second persistent writer excluded")
		config.persistence_enabled = false
		_check(_sdk.configure(config), "memory-only worker configures without the reservation")
		_check(_sdk.get_status().consent and _sdk.track("memory_worker"), "memory-only worker can record")
		_check(await _sdk.flush_and_wait(2.0), "memory-only worker can deliver")
		quit(int(_failed))
		return
	_check(_sdk.configure({
		"endpoint": endpoint, "project_identifier": "process-fixture", "ingestion_key": "fixture-test-key",
		"enabled": true, "flush_interval": 30.0, "source": "testing",
	}), "configure")
	match mode:
		"write":
			_check(_sdk.track("restart", {"int": 9007199254740993, "float": 1.0, "text": "é🪼"}), "queue before shutdown")
			var queue = _sdk._queue
			var file := FileAccess.open("user://expected-wire.json", FileAccess.WRITE)
			_check(file.store_buffer(queue.body(queue.batch(_sdk._owner, 10, 524288))), "record exact source bytes")
			file.close()
			_check(_sdk.set_enabled(false), "operational disable")
		"read", "recover":
			_check(_sdk.get_status().pending == 1, "restored pending event")
			if mode == "recover":
				_check(_sdk.get_status().storage_error == "queue_recovered_from_temp", "recover last good temp")
			_check(await _sdk.flush_and_wait(5.0), "flush after restore")
			_check(_sdk.track("identity_after_restart"), "same installation, new runtime")
			_check(await _sdk.flush_and_wait(5.0), "flush identity probe")
		"write_isolated":
			_check(_sdk.track("should_be_deleted"), "first destination")
			_check(_sdk.configure({"ingestion_key": "fixture-other-key"}), "second key")
			_check(_sdk.track("also_deleted"), "second destination")
		"check_disabled":
			_check(_sdk.get_status().pending == 1, "restored pending before disabling storage")
			_check(_sdk.configure({"persistence_enabled": false}), "disable persistence")
			_check(_sdk.get_status().pending == 1 and _sdk.get_status().persisted_bytes == 0, "memory-only queue")
			_check(_sdk.set_enabled(false), "operational disable")
		"check_empty":
			_check(_sdk.get_status().pending + _sdk.get_status().isolated == 0, "no saved queue")
		"write_expired":
			_check(_sdk.track("expired"), "queue event for age probe")
			var row: Dictionary = _sdk._queue.rows[_sdk._queue.sequence]
			_sdk._queue.remove(_sdk._queue.sequence)
			_sdk._queue.add(row.owner, row.time - 8 * 86400.0, row.wire, row.bytes)
		"check_expired":
			_check(_sdk.get_status().pending == 0, "expired queue event removed on restore")
			_check(_sdk.get_status().drop_reasons.get("queue_expired", 0) == 1, "expiry diagnostic")
		"deny":
			_check(_sdk.get_status().isolated + _sdk.get_status().pending == 2, "restored both destinations")
			_check(_sdk.set_collection_consent(false), "withdraw across destinations")
			_check(_sdk.get_status().isolated + _sdk.get_status().pending == 0, "cleared in memory")
		"check_denied":
			_check(before.storage_error.is_empty(), "privacy state readable by the active writer")
			_check(not _sdk.get_status().consent, "consent remains off after startup")
			_check(not _sdk.track("must_not_send"), "recording remains blocked after configure")
		"lock_hold":
			print("WRITER_READY")
			await create_timer(3.0).timeout
		"corrupt":
			_check(_sdk.get_status().pending == 0, "bad snapshot ignored")
			_check(_sdk.get_status().storage_error == "queue_checksum_invalid", "corruption diagnostic")
		"bench":
			var start := Time.get_ticks_usec()
			var payload := {"sample": "a".repeat(512), "integer": 9007199254740993, "float": 1.0}
			for index in 3000:
				if not _sdk.track("benchmark", payload):
					_check(false, "benchmark track")
					break
			var setup_ms := (Time.get_ticks_usec() - start) / 1000.0
			start = Time.get_ticks_usec()
			_sdk._checkpoint(true)
			var checkpoint_ms := (Time.get_ticks_usec() - start) / 1000.0
			print("Checkpoint benchmark: 3000 tracks %.1f ms total, %d bytes checkpointed in %.1f ms." % [
				setup_ms, _sdk.get_status().persisted_bytes, checkpoint_ms])
			_check(_sdk.get_status().persisted_bytes > 1000000, "benchmark persisted")
			_check(_sdk.set_collection_consent(false), "clean fixture")
		_:
			_check(false, "unknown process probe")
	quit(int(_failed))


func _check(condition: bool, label: String) -> void:
	if not condition:
		printerr("Process probe failed: ", label, " ", _sdk.get_status())
		_failed = true

