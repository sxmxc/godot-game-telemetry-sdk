extends GutTest

const Store = preload("res://addons/game_telemetry_sdk/telemetry_store.gd")

var _http := OS.get_environment("TELEMETRY_TEST_HTTP")
var _tls := OS.get_environment("TELEMETRY_TEST_TLS")
var _tls_trusted := OS.get_environment("TELEMETRY_TEST_TRUSTED") == "1"


func before_each() -> void:
	if _http.is_empty():
		return
	assert_true(GameTelemetrySDK.set_collection_consent(false))
	assert_true(GameTelemetrySDK.set_collection_consent(true))
	assert_true(GameTelemetrySDK.configure({
		"endpoint": _http, "project_identifier": "fixture", "ingestion_key": "fixture-test-key",
		"enabled": true, "persistence_enabled": false, "flush_interval": 30.0, "batch_size": 10,
		"retry_initial_seconds": 0.10, "retry_max_seconds": 0.15, "request_timeout": 2.0,
		"max_queued_events": 10000, "max_batch_bytes": 524288, "allow_untrusted_ssl": false,
		"anonymous_identity": true, "session_enabled": true,
	}))


func test_typed_wire_through_real_http_and_snapshot() -> void:
	if not _available():
		return
	var started := GameTelemetrySDK.get_status().delivered as int
	assert_true(GameTelemetrySDK.set_context({"environment": "test", "player_id": "first"}))
	assert_eq(GameTelemetrySDK.start_run("run-42"), "run-42")
	var data := {"types": [-(9223372036854775807) - 1, 9223372036854775807, 9007199254740993,
		1, 1.0, 1.2345678901234567, PackedByteArray([1, 0, 0, 0, 0, 0, 0, 0]).decode_double(0),
		1.7976931348623157e308, PackedByteArray([0, 0, 0, 0, 0, 0, 0, 128]).decode_double(0), true, false, null, {}, []],
		"🪼": "é" + String.chr(1) + String.chr(11) + "\\v\n"}
	assert_true(GameTelemetrySDK.track("typed", data))
	data.types[0] = 0
	assert_true(GameTelemetrySDK.set_player_id(null))
	GameTelemetrySDK.end_run()
	assert_true(GameTelemetrySDK.track("typed.second", {"": ""}))
	get_tree().paused = true
	var drained := await GameTelemetrySDK.flush_and_wait(3.0)
	get_tree().paused = false
	assert_true(drained)
	assert_eq(GameTelemetrySDK.get_status().delivered, started + 2)


func test_binary64_round_trip_for_deterministic_bit_patterns() -> void:
	if not _available():
		return
	var numbers: Array[float] = []
	for index in 512:
		var value := str(index).sha256_buffer().decode_double(0)
		if is_finite(value):
			numbers.append(value)
	assert_true(GameTelemetrySDK.track("binary64", {"numbers": numbers}))
	assert_true(await GameTelemetrySDK.flush_and_wait(3.0))


func test_transient_and_ambiguous_responses_keep_exact_payload() -> void:
	if not _available():
		return
	for http_code: String in ["HTTP500", "HTTP503", "HTTP408", "HTTP502", "incomplete", "receipt_count",
			"receipt_type", "receipt_json", "HTTP201", "HTTP204", "too_large_response", "timeout"]:
		assert_true(GameTelemetrySDK.track(http_code, {"number": 9007199254740993}))
		assert_true(await GameTelemetrySDK.flush_and_wait(5.0), http_code)


func test_retry_after_sets_minimum_and_manual_flush_respects_it() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.track("rate_limit"))
	assert_false(await GameTelemetrySDK.flush_and_wait(0.5))
	assert_eq(GameTelemetrySDK.get_status().last_http_status, 429)
	assert_gt(GameTelemetrySDK.get_status().retry_in_seconds, 0.1)
	GameTelemetrySDK.flush()
	assert_true(await GameTelemetrySDK.flush_and_wait(3.0))


func test_retry_after_and_suspension_follow_their_destinations() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.track("rate_switch"))
	assert_false(await GameTelemetrySDK.flush_and_wait(0.35))
	assert_gt(GameTelemetrySDK.get_status().retry_in_seconds, 1.0)
	assert_true(GameTelemetrySDK.configure({"project_identifier": "independent"}))
	assert_eq(GameTelemetrySDK.get_status().retry_in_seconds, 0.0)
	assert_true(GameTelemetrySDK.track("independent"))
	assert_true(await GameTelemetrySDK.flush_and_wait(0.8))
	assert_true(GameTelemetrySDK.configure({"project_identifier": "fixture"}))
	assert_gt(GameTelemetrySDK.get_status().retry_in_seconds, 0.25)
	assert_true(GameTelemetrySDK.rotate_ingestion_key("fixture-rotated-key", true))
	assert_gt(GameTelemetrySDK.get_status().retry_in_seconds, 0.25)
	assert_true(await GameTelemetrySDK.flush_and_wait(3.5))
	assert_true(GameTelemetrySDK.track("HTTP401_switch"))
	assert_false(await GameTelemetrySDK.flush_and_wait(1.5))
	assert_true(GameTelemetrySDK.configure({"project_identifier": "independent"}))
	assert_false(GameTelemetrySDK.get_status().suspended)
	assert_true(GameTelemetrySDK.configure({"project_identifier": "fixture"}))
	assert_true(GameTelemetrySDK.get_status().suspended)
	assert_true(GameTelemetrySDK.resume_delivery())
	assert_true(await GameTelemetrySDK.flush_and_wait(2.0))


func test_configuration_errors_suspend_until_explicit_resume() -> void:
	if not _available():
		return
	for http_code: String in ["HTTP401", "HTTP403", "HTTP404", "HTTP405", "HTTP415", "redirect", "global422", "proxy413"]:
		assert_true(GameTelemetrySDK.track(http_code))
		assert_false(await GameTelemetrySDK.flush_and_wait(2.0), http_code)
		assert_true(GameTelemetrySDK.get_status().suspended, http_code)
		assert_eq(GameTelemetrySDK.get_status().pending, 1, http_code)
		assert_true(GameTelemetrySDK.configure({"environment": "testing"}))
		assert_true(GameTelemetrySDK.get_status().suspended, http_code)
		assert_true(GameTelemetrySDK.resume_delivery())
		assert_true(await GameTelemetrySDK.flush_and_wait(3.0), http_code)


func test_subdivision_and_confirmed_singleton_drops() -> void:
	if not _available():
		return
	var delivered := GameTelemetrySDK.get_status().delivered as int
	var dropped := GameTelemetrySDK.get_status().dropped as int
	for batch: String in ["batch413.first", "batch413.bad", "batch413.last"]:
		assert_true(GameTelemetrySDK.track(batch))
	assert_false(await GameTelemetrySDK.flush_and_wait(4.0))
	assert_true(await GameTelemetrySDK.flush_and_wait(4.0))
	assert_eq(GameTelemetrySDK.get_status().delivered, delivered + 2)
	assert_eq(GameTelemetrySDK.get_status().dropped, dropped + 1)
	for field: String in ["field422.first", "field422.bad", "field422.last"]:
		assert_true(GameTelemetrySDK.track(field))
	assert_false(await GameTelemetrySDK.flush_and_wait(4.0))
	assert_true(await GameTelemetrySDK.flush_and_wait(4.0))
	assert_eq(GameTelemetrySDK.get_status().delivered, delivered + 4)
	assert_eq(GameTelemetrySDK.get_status().dropped, dropped + 2)
	for index in 8:
		assert_true(GameTelemetrySDK.track("recovered_batch"))
	assert_true(await GameTelemetrySDK.flush_and_wait(3.0))


func test_lower_server_count_and_byte_caps_remain_effective() -> void:
	if not _available():
		return
	for index in 10:
		assert_true(GameTelemetrySDK.track("server_count"))
	assert_true(await GameTelemetrySDK.flush_and_wait(4.0))
	for index in 10:
		assert_true(GameTelemetrySDK.track("server_count_later"))
	assert_true(await GameTelemetrySDK.flush_and_wait(4.0))
	assert_true(GameTelemetrySDK.configure({"project_identifier": "byte-test"}))
	for index in 10:
		assert_true(GameTelemetrySDK.track("server_bytes", {"sample": "x".repeat(500)}))
	assert_true(await GameTelemetrySDK.flush_and_wait(4.0))
	for index in 10:
		assert_true(GameTelemetrySDK.track("server_bytes_later", {"sample": "x".repeat(500)}))
	assert_true(await GameTelemetrySDK.flush_and_wait(4.0))


func test_offline_backlog_recovers_in_full_batches() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.configure({"batch_size": 100, "retry_initial_seconds": 0.1, "retry_max_seconds": 0.15}))
	var started := Time.get_ticks_msec()
	var delivered: int = GameTelemetrySDK.get_status().delivered
	for tick in 20:
		for offset in 50:
			assert_true(GameTelemetrySDK.track("backlog", {"index": tick * 50 + offset, "value": 1.25}))
		await get_tree().create_timer(0.03).timeout
	assert_true(await GameTelemetrySDK.flush_and_wait(8.0))
	assert_eq(GameTelemetrySDK.get_status().delivered, delivered + 1000)
	print("Fixture recovery for 1,000 events after transient storage failure: %d ms." % (Time.get_ticks_msec() - started))


func test_ownership_rotation_and_atomic_config() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.track("rotate"))
	assert_false(GameTelemetrySDK.configure({"batch_size": 0, "ingestion_key": "ignored"}))
	assert_eq(GameTelemetrySDK.get_status().pending, 1)
	assert_true(GameTelemetrySDK.configure({"ingestion_key": "fixture-other-key"}))
	assert_eq(GameTelemetrySDK.get_status().pending, 0)
	assert_eq(GameTelemetrySDK.get_status().isolated, 1)
	assert_false(GameTelemetrySDK.rotate_ingestion_key("fixture-test-key"))
	assert_false(GameTelemetrySDK.rotate_ingestion_key("", true))
	assert_true(GameTelemetrySDK.configure({"ingestion_key": "fixture-test-key"}))
	assert_eq(GameTelemetrySDK.get_status().pending, 1)
	assert_true(GameTelemetrySDK.rotate_ingestion_key("fixture-rotated-key", true))
	assert_eq(GameTelemetrySDK.get_status().pending, 1)
	assert_eq(GameTelemetrySDK.get_status().isolated, 0)
	assert_true(await GameTelemetrySDK.flush_and_wait(3.0))


func test_overflow_protects_in_flight_and_snapshot_ignores_new_events() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.configure({"batch_size": 1, "max_queued_events": 2}))
	assert_true(GameTelemetrySDK.track("slow"))
	GameTelemetrySDK.flush()
	await wait_until(func(): return GameTelemetrySDK.get_status().in_flight == 1, 1.0)
	assert_eq(GameTelemetrySDK.get_status().in_flight, 1)
	assert_true(GameTelemetrySDK.track("evicted"))
	assert_true(GameTelemetrySDK.track("overflow.last"))
	assert_gt(GameTelemetrySDK.get_status().drop_reasons.get("queue_capacity", 0), 0)
	_track_after_first(GameTelemetrySDK.get_status().delivered)
	assert_true(await GameTelemetrySDK.flush_and_wait(3.0))
	assert_gt(_pending_work(), 0)
	assert_true(await GameTelemetrySDK.flush_and_wait(3.0))


func _track_after_first(delivered: int) -> void:
	for step in 40:
		await get_tree().create_timer(0.05).timeout
		if GameTelemetrySDK.get_status().delivered > delivered:
			GameTelemetrySDK.track("after_snapshot")
			return


func test_count_byte_and_timer_flush() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.configure({"batch_size": 2, "max_batch_bytes": 1024}))
	assert_true(GameTelemetrySDK.track("count_cap.first"))
	assert_true(GameTelemetrySDK.track("count_cap.last"))
	await wait_until(func(): return _pending_work() == 0, 2.0)
	assert_eq(_pending_work(), 0)
	assert_true(GameTelemetrySDK.configure({"batch_size": 10}))
	assert_false(GameTelemetrySDK.track("oversized", {"pad": "x".repeat(1200)}))
	for index in 3:
		assert_true(GameTelemetrySDK.track("byte_cap", {"pad": "é".repeat(210)}))
	await wait_until(func(): return _pending_work() == 0, 2.0)
	assert_eq(_pending_work(), 0)
	assert_true(GameTelemetrySDK.configure({"flush_interval": 0.25}))
	assert_true(GameTelemetrySDK.track("timer"))
	await wait_until(func(): return _pending_work() == 0, 2.0)
	assert_eq(_pending_work(), 0)


func _pending_work() -> int:
	var status := GameTelemetrySDK.get_status()
	return status.pending + status.in_flight


func test_destination_switch_and_privacy_fence_delayed_response() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.track("slow.fenced"))
	GameTelemetrySDK.flush()
	await wait_until(func(): return GameTelemetrySDK.get_status().in_flight == 1, 1.0)
	assert_true(GameTelemetrySDK.configure({"project_identifier": "other"}))
	assert_eq(GameTelemetrySDK.get_status().in_flight, 0)
	assert_eq(GameTelemetrySDK.get_status().isolated, 1)
	assert_true(GameTelemetrySDK.set_collection_consent(false))
	assert_true(GameTelemetrySDK.set_enabled(true))
	assert_false(GameTelemetrySDK.track("must_not_send"))
	await wait_seconds(0.8)
	assert_eq(GameTelemetrySDK.get_status().isolated, 0)
	assert_eq(GameTelemetrySDK.get_status().pending, 0)


func test_shared_consent_detects_withdrawal_followed_by_a_grant() -> void:
	if not _available():
		return
	assert_true(GameTelemetrySDK.track("must_not_send"))
	var other_process_store := Store.new()
	assert_true(other_process_store.open(false))
	assert_true(other_process_store.deny())
	assert_true(other_process_store.allow())
	await wait_until(func(): return not GameTelemetrySDK.get_status().consent, 1.0)
	assert_false(GameTelemetrySDK.get_status().consent)
	assert_eq(_pending_work(), 0)
	assert_true(GameTelemetrySDK.set_collection_consent(true))


func test_tls_verification_toggle() -> void:
	if not _available():
		return
	if _tls.is_empty():
		pending("Self-signed fixture requires OpenSSL.")
		return
	assert_true(GameTelemetrySDK.configure({
		"endpoint": _tls, "retry_initial_seconds": 1.5, "retry_max_seconds": 1.5,
	}))
	assert_true(GameTelemetrySDK.track("tls"))
	if _tls_trusted:
		assert_true(await GameTelemetrySDK.flush_and_wait(3.0))
		return
	assert_false(await GameTelemetrySDK.flush_and_wait(0.5))
	assert_engine_error("TLS handshake error")
	assert_true(GameTelemetrySDK.get_status().last_delivery.begins_with("transport_"))
	assert_true(GameTelemetrySDK.configure({"allow_untrusted_ssl": true}))
	assert_true(await GameTelemetrySDK.flush_and_wait(3.0))
	assert_true(GameTelemetrySDK.configure({"allow_untrusted_ssl": false}))
	assert_true(GameTelemetrySDK.track("tls.must_fail"))
	assert_false(await GameTelemetrySDK.flush_and_wait(0.5))
	assert_engine_error("TLS handshake error")
	assert_eq(GameTelemetrySDK.get_status().pending, 1)
	assert_true(GameTelemetrySDK.set_enabled(false))


func _available() -> bool:
	if _http.is_empty():
		pending("Run python tests/run.py to start the HTTP fixture.")
		return false
	return true
