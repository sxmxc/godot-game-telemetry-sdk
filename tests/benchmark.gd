extends Node

const Event = preload("res://addons/game_telemetry_sdk/telemetry_event.gd")
const Queue = preload("res://addons/game_telemetry_sdk/telemetry_queue.gd")
const Store = preload("res://addons/game_telemetry_sdk/telemetry_store.gd")

var _sdk: Node


func _ready() -> void:
	call_deferred("_run")


func _run() -> void:
	_sdk = get_tree().root.get_node("GameTelemetrySDK")
	Engine.max_fps = 120
	if not _sdk.configure({
		"endpoint": "http://127.0.0.1:1/v1/events", "project_identifier": "benchmark",
		"ingestion_key": "fixture-test-key", "enabled": true, "flush_interval": 300.0,
		"batch_size": 2000, "max_queued_events": 25000, "max_queue_bytes": 33554432,
	}):
		printerr(_sdk.get_status())
		get_tree().quit(1)
		return
	print("Benchmark build ", "debug/editor" if OS.is_debug_build() else "release export")
	for profile: Array in [[0, 0], [120, 48], [3000, 256], [10000, 516], [18000, 850]]:
		await _workload(profile[0], profile[1])
	var salt_start := Time.get_ticks_usec()
	for index in 1000:
		Event.uuid()
	print("1000 secure UUIDs: %.2f ms." % _ms(salt_start))
	_sdk.set_collection_consent(false)
	get_tree().quit()


func _workload(count: int, sample_bytes: int) -> void:
	_sdk._queue = Queue.new()
	_sdk._dirty = false
	var payload := {"index": 9007199254740993, "sample": "a".repeat(sample_bytes),
		"nested": {"position": [1.0, 2.4], "checked": true}}
	var queue: RefCounted = _sdk._queue
	var now := Time.get_unix_time_from_system()
	var limits: Dictionary = _sdk._config
	var construction := PackedInt64Array()
	var insertion := PackedInt64Array()
	for index in count:
		var start := Time.get_ticks_usec()
		var observation: Dictionary = _sdk._event.make("bench.observed", payload, {}, now, limits)
		var wire_size: int = observation.wire.to_utf8_buffer().size()
		construction.append(Time.get_ticks_usec() - start)
		start = Time.get_ticks_usec()
		queue.add(_sdk._owner, now, observation.wire, wire_size)
		insertion.append(Time.get_ticks_usec() - start)
	var start := Time.get_ticks_usec()
	queue.body(queue.batch(_sdk._owner, 100, 524288))
	var batch_ms := _ms(start)
	start = Time.get_ticks_usec()
	_sdk._prune()
	var expiry_ms := _ms(start)
	start = Time.get_ticks_usec()
	var rows: Array = queue.snapshot()
	var snapshot_ms := _ms(start)
	var phases := _checkpoint_phases(rows)

	var baseline := await _frames()
	await get_tree().process_frame
	var checkpoint_frame_start := Time.get_ticks_usec()
	start = checkpoint_frame_start
	_sdk._dirty = true
	_sdk._checkpoint()
	var main_ms := _ms(start)
	var peak_frames := PackedInt64Array()
	await get_tree().process_frame
	peak_frames.append(Time.get_ticks_usec() - checkpoint_frame_start)
	_sdk._store.finish_snapshot()
	while _sdk._store.busy():
		var frame_start := Time.get_ticks_usec()
		await get_tree().process_frame
		peak_frames.append(Time.get_ticks_usec() - frame_start)
		_sdk._store.finish_snapshot()
	var async_ms := _ms(start)
	var store_bytes: int = _sdk.get_status().persisted_bytes
	start = Time.get_ticks_usec()
	_sdk._queue = Queue.new()
	_sdk._restore()
	var restore_ms := _ms(start)
	print("Events %d, %.2f MiB. Build incl. validation and JSON p95 %.1f us max %.1f us. Insert p95 %.1f us. Batch %.2f ms. Expiry %.2f ms." % [
		count, store_bytes / 1048576.0, _percentile(construction, 0.95), _percentile(construction, 1.0),
		_percentile(insertion, 0.95), batch_ms, expiry_ms])
	print("Snapshot %.2f ms, encode %.2f ms, hash %.2f ms, write %.2f ms, replace %.2f ms, restore %.2f ms. Async submission %.2f ms, elapsed %.2f ms. Frame baseline max %.2f ms, during max %.2f ms." % [
		snapshot_ms, phases[0], phases[1], phases[2], phases[3], restore_ms, main_ms, async_ms,
		_percentile(baseline, 1.0) / 1000.0, _percentile(peak_frames, 1.0) / 1000.0])


func _checkpoint_phases(rows: Array) -> Array[float]:
	var start := Time.get_ticks_usec()
	var bytes := var_to_bytes({"format": Store.FORMAT, "rows": rows, "identities": {}})
	var encode := _ms(start)
	start = Time.get_ticks_usec()
	var checksum: PackedByteArray = _sdk._store._digest(bytes)
	var hash_ms := _ms(start)
	start = Time.get_ticks_usec()
	var file := FileAccess.open("user://bench.tmp", FileAccess.WRITE)
	file.store_buffer(checksum)
	file.store_buffer(bytes)
	file.flush()
	file.close()
	var write_ms := _ms(start)
	start = Time.get_ticks_usec()
	DirAccess.rename_absolute("user://bench.tmp", "user://bench.bin")
	return [encode, hash_ms, write_ms, _ms(start)]


func _frames() -> PackedInt64Array:
	var samples := PackedInt64Array()
	for index in 8:
		var start := Time.get_ticks_usec()
		await get_tree().process_frame
		samples.append(Time.get_ticks_usec() - start)
	return samples


func _percentile(values: PackedInt64Array, quantile: float) -> float:
	if values.is_empty():
		return 0.0
	values.sort()
	return float(values[ceili(values.size() * quantile) - 1])


func _ms(start: int) -> float:
	return (Time.get_ticks_usec() - start) / 1000.0

