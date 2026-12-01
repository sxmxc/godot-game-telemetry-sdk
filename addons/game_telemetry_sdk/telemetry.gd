extends Node

const Config = preload("res://addons/game_telemetry_sdk/telemetry_config.gd")
const Event = preload("res://addons/game_telemetry_sdk/telemetry_event.gd")
const Queue = preload("res://addons/game_telemetry_sdk/telemetry_queue.gd")
const Store = preload("res://addons/game_telemetry_sdk/telemetry_store.gd")
const Response = preload("res://addons/game_telemetry_sdk/telemetry_response.gd")
const CHECKPOINT_SECONDS := 5.0
const MAX_ISOLATION_FAILURES := 12
const MAX_RESPONSE_BYTES := 16384

var _config := Config.defaults()
var _event := Event.new()
var _queue := Queue.new()
var _store := Store.new()
var _response := Response.new()
var _owner_pattern := RegEx.create_from_string("\\A[a-f0-9]{64}\\z")
var _rng := RandomNumberGenerator.new()
var _owner := ""
var _context := {}
var _identities := {}
var _session := ""
var _consent := false
var _background := false
var _dirty := false
var _config_error := ""
var _last_rejection := ""
var _last_delivery := ""
var _last_http_status := 0
var _delivered := 0
var _dropped := 0
var _drop_reasons := {}

var _timer: Timer
var _request: HTTPRequest
var _request_deadline := 0.0
var _in_flight: Array[int] = []
var _protected := {}
var _protected_bytes := 0
var _waiters: Dictionary = {}
var _waiter_sequence := 0
var _urgent := false
var _suspended := false
var _failures := 0
var _isolation_failures := 0
var _split_limit := 2000
var _retry_at := 0.0
var _flush_at := 0.0
var _checkpoint_at := 0.0
var _prune_at := 0.0
var _next_log_at := 0.0


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	_session = Event.uuid()
	_rng.randomize()
	var loaded := Config.read()
	_config_error = loaded.get("error", "")
	_config = loaded.get("values", _config)
	_owner = Config.destination(_config)
	if _store.open():
		_consent = not _store.opted_out()
		if not _consent:
			_store.erase()
		elif _config.persistence_enabled:
			_restore()
		else:
			_store.erase()
	_timer = Timer.new()
	_timer.ignore_time_scale = true
	_timer.wait_time = 0.1
	_timer.timeout.connect(_tick)
	add_child(_timer)
	_timer.start()
	_flush_at = _clock() + _config.flush_interval
	_checkpoint_at = _clock() + CHECKPOINT_SECONDS
	_prune_at = _clock() + 1.0


func _notification(what: int) -> void:
	if _timer == null:
		return
	match what:
		NOTIFICATION_APPLICATION_PAUSED:
			_background = true
			_checkpoint()
		NOTIFICATION_APPLICATION_RESUMED:
			_background = false
		NOTIFICATION_WM_CLOSE_REQUEST:
			_checkpoint()


func _exit_tree() -> void:
	_cancel_request()
	_checkpoint()
	_store.close()


## Atomically merges flat settings into the current configuration.
func configure(overrides: Dictionary) -> bool:
	var candidate := _config.duplicate()
	candidate.merge(overrides, true)
	var error := Config.validate(candidate)
	if not error.is_empty():
		_reject("invalid_config:" + error)
		return false
	if _config.persistence_enabled and not candidate.persistence_enabled and _store.writable() and not _store.erase():
		return _reject("persistence_disable_failed")
	var owner := Config.destination(candidate)
	if owner != _owner:
		_switch_destination(owner)
	if candidate.max_queue_bytes < _config.max_queue_bytes or candidate.max_queued_events < _config.max_queued_events:
		_cancel_request()
	if _config.enabled and not candidate.enabled:
		_invalidate_waiters()
	_config = candidate
	_config_error = ""
	_last_rejection = ""
	_prune()
	_trim()
	_dirty = true
	_flush_at = _clock() + _config.flush_interval
	return true


## The operator must confirm the new key belongs to the active key's actual backend project.
func rotate_ingestion_key(new_key: String, confirmed_same_project: bool = false) -> bool:
	if not confirmed_same_project or _owner.is_empty() or not _consent or new_key.is_empty():
		return false
	var old_owner := _owner
	var old_identity: String = _identities.get(old_owner, "")
	var old_session := _session
	var old_context := _context.duplicate()
	if not configure({"ingestion_key": new_key}) or _owner.is_empty():
		return false
	if old_owner == _owner:
		return resume_delivery()
	_session = old_session
	_context = old_context
	_queue.rotate(old_owner, _owner)
	if not old_identity.is_empty():
		_identities.erase(old_owner)
		if not _identities.has(_owner):
			_identities[_owner] = old_identity
	_dirty = true
	_checkpoint()
	return true


func resume_delivery() -> bool:
	if _owner.is_empty() or not _consent:
		return false
	_suspended = false
	_isolation_failures = 0
	_split_limit = 2000
	flush()
	return true


func set_enabled(enabled: bool) -> bool:
	return configure({"enabled": enabled})


## Returns whether local consent persistence and requested deletion succeeded.
func set_collection_consent(allowed: bool) -> bool:
	if allowed:
		if _consent:
			return true
		if not _store.allow():
			return false
		_consent = true
		_session = Event.uuid()
		return true
	_consent = false
	_invalidate_waiters()
	_cancel_request()
	var saved := _store.deny()
	_dropped += _queue.rows.size()
	if not _queue.rows.is_empty():
		_drop_reasons.privacy = _drop_reasons.get("privacy", 0) + _queue.rows.size()
	_queue = Queue.new()
	_identities.clear()
	_context.clear()
	_session = ""
	_urgent = false
	_suspended = false
	_failures = 0
	_isolation_failures = 0
	_last_delivery = ""
	_last_http_status = 0
	_dirty = false
	var consent_error: String = _store.error
	var erased := _store.erase()
	if not saved:
		_store.error = consent_error
	return saved and erased


func set_context(context: Dictionary) -> bool:
	for key: Variant in context:
		if key is not String or key not in Event.METADATA or not Event.metadata_valid(context[key]):
			return _reject("invalid_context")
	_context.merge(context, true)
	return true


## Null explicitly omits player identity. Use clear_context(["player_id"]) to restore the default.
func set_player_id(player_id: Variant) -> bool:
	return set_context({"player_id": player_id})


func clear_context(fields: Array = []) -> void:
	if fields.is_empty():
		_context.clear()
	for field: Variant in fields:
		if field is String and field in Event.METADATA:
			_context.erase(field)


func start_run(run_id: Variant = null) -> String:
	if run_id == null:
		run_id = Event.uuid()
	if run_id == null or not Event.metadata_valid(run_id):
		_reject("invalid_run_id")
		return ""
	_context.run_id = run_id
	return run_id


func end_run() -> void:
	_context.erase("run_id")


## Returns local acceptance. Delivery and any later eviction are visible through get_status().
func track(event_name: Variant, properties: Variant = {}) -> bool:
	if not _consent:
		return _reject("collection_not_allowed")
	if not _config.enabled or _owner.is_empty():
		return _reject("collection_inactive")
	var now := Time.get_unix_time_from_system()
	var encoded := _event.make(event_name, properties, _metadata(), now, _config)
	if encoded.has("error"):
		return _reject(encoded.error)
	var size: int = encoded.wire.to_utf8_buffer().size()
	if size + Queue.ENVELOPE_BYTES > _config.max_batch_bytes:
		return _reject("event_exceeds_batch")
	var charge := size + Store.RECORD_OVERHEAD
	if charge > _config.max_queue_bytes:
		return _reject("event_exceeds_queue")
	if _protected.size() >= _config.max_queued_events or _protected_bytes + charge > _config.max_queue_bytes:
		return _reject("queue_full_in_flight")
	while _queue.rows.size() >= _config.max_queued_events or _queue.total_bytes + charge > _config.max_queue_bytes:
		if not _evict_oldest():
			return _reject("queue_full_in_flight")
	_queue.add(_owner, now, encoded.wire, size)
	_dirty = true
	_last_rejection = ""
	if _queue.ids(_owner).size() >= _config.batch_size \
			or _queue.bytes_by_owner[_owner] + Queue.ENVELOPE_BYTES - 1 >= _config.max_batch_bytes:
		flush()
	return true


func flush() -> void:
	_urgent = true


## Reports whether all events pending at entry were acknowledged before the deadline.
func flush_and_wait(timeout: float = 30.0) -> bool:
	var pending: Dictionary = _queue.ids(_owner)
	if pending.is_empty():
		return true
	if not is_finite(timeout) or timeout <= 0.0 or not _can_send() or _waiters.size() >= 32:
		return false
	var first := 0
	for id: int in pending:
		first = id
		break
	var deadline := _clock() + timeout
	var watch := {"first": first, "last": _queue.sequence, "deadline": deadline, "complete": false, "failed": false}
	_waiter_sequence += 1
	var waiter_id := _waiter_sequence
	_waiters[waiter_id] = watch
	flush()
	while not watch.complete and not watch.failed and _can_send() and _clock() < deadline:
		await get_tree().create_timer(minf(0.05, maxf(0.001, deadline - _clock())), true, false, true).timeout
	_waiters.erase(waiter_id)
	return watch.complete


func get_status() -> Dictionary:
	var active_count: int = _queue.ids(_owner).size()
	return {
		"configured": not _owner.is_empty(), "config_error": _config_error,
		"enabled": _config.enabled, "consent": _consent, "suspended": _suspended,
		"background": _background, "pending": active_count - _in_flight.size(), "in_flight": _in_flight.size(),
		"isolated": _queue.rows.size() - active_count, "queue_bytes": _queue.total_bytes,
		"delivered": _delivered, "dropped": _dropped, "drop_reasons": _drop_reasons.duplicate(),
		"persistence_enabled": _config.persistence_enabled, "persisted_bytes": _store.persisted_bytes,
		"storage_error": _store.error, "consecutive_failures": _failures,
		"last_delivery": _last_delivery, "last_http_status": _last_http_status,
		"last_rejection": _last_rejection, "retry_in_seconds": maxf(0.0, _retry_at - _clock()),
		"session_id": _context.get("session_id", _session if _config.session_enabled and _consent else null),
		"run_id": _context.get("run_id"), "allow_untrusted_ssl": _config.allow_untrusted_ssl,
		"web_delivery_supported": not OS.has_feature("web"),
	}


func _metadata() -> Dictionary:
	var application_version: Variant = ProjectSettings.get_setting("application/config/version", "")
	var result := {
		"session_id": _session if _config.session_enabled else null,
		"version": _config.version_override if not _config.version_override.is_empty() else application_version,
		"platform": OS.get_name(), "environment": _config.environment, "source": _config.source,
		"balance_revision": _config.balance_revision,
	}
	result.merge(_context, true)
	if not result.has("player_id") and _config.anonymous_identity:
		if not _identities.has(_owner):
			if _identities.size() >= Store.MAX_IDENTITIES:
				for oldest: String in _identities:
					_identities.erase(oldest)
					break
			_identities[_owner] = Event.uuid()
			_dirty = true
		result.player_id = _identities[_owner]
	for key: String in result.keys():
		if result[key] == null or result[key] == "" or not Event.metadata_valid(result[key]):
			result.erase(key)
	return result


func _switch_destination(owner: String) -> void:
	_invalidate_waiters()
	_cancel_request()
	_context.clear()
	_session = Event.uuid() if _consent else ""
	_owner = owner
	_urgent = false
	_suspended = false
	_failures = 0
	_isolation_failures = 0
	_split_limit = 2000
	_last_delivery = ""
	_last_http_status = 0


func _invalidate_waiters() -> void:
	for watch: Dictionary in _waiters.values():
		watch.failed = true


func _has_pending_through(sequence: int) -> bool:
	var id: int = _queue.first(_owner)
	return id > 0 and id <= sequence


func _reject(reason: String) -> bool:
	_last_rejection = reason
	return false


func _clock() -> float:
	return Time.get_ticks_msec() / 1000.0


func _tick() -> void:
	var now := _clock()
	if _request != null and now >= _request_deadline:
		_cancel_request()
		_last_http_status = 0
		_retry("request_timeout")
	if now >= _prune_at:
		_prune_at = now + 1.0
		_prune()
	if not _background and now >= _checkpoint_at:
		_checkpoint_at = now + CHECKPOINT_SECONDS
		_checkpoint()
	if _request == null and _can_send() and now >= _retry_at and (_urgent or now >= _flush_at):
		_send(now)


func _can_send() -> bool:
	return _consent and _config.enabled and not _owner.is_empty() and not _background \
		and not _suspended and not OS.has_feature("web")


func _send(now: float) -> void:
	_flush_at = now + _config.flush_interval
	var first_id: int = _queue.first(_owner)
	while first_id > 0 and _queue.rows[first_id].bytes + Queue.ENVELOPE_BYTES > _config.max_batch_bytes:
		_drop(first_id, "event_exceeds_batch")
		first_id = _queue.first(_owner)
	_in_flight = _queue.batch(_owner, mini(_config.batch_size, _split_limit), _config.max_batch_bytes)
	if _in_flight.is_empty():
		_urgent = false
		return
	for id: int in _in_flight:
		_protected[id] = true
		_protected_bytes += _queue.rows[id].bytes + Store.RECORD_OVERHEAD
	var request := HTTPRequest.new()
	request.max_redirects = 0
	request.body_size_limit = MAX_RESPONSE_BYTES
	request.accept_gzip = false
	request.use_threads = true
	request.set_tls_options(TLSOptions.client_unsafe() if _config.allow_untrusted_ssl else TLSOptions.client())
	request.request_completed.connect(_completed.bind(request), CONNECT_ONE_SHOT)
	add_child(request)
	_request = request
	_request_deadline = _clock() + _config.request_timeout
	var headers := PackedStringArray(["Authorization: Bearer " + _config.ingestion_key, "Content-Type: application/json"])
	var result := request.request_raw(_config.endpoint, headers, HTTPClient.METHOD_POST, _queue.body(_in_flight))
	if result != OK:
		_cancel_request()
		_retry("request_start_failed")


func _cancel_request() -> void:
	if is_instance_valid(_request):
		var request := _request
		_request = null
		request.cancel_request()
		request.queue_free()
	_in_flight = []
	_protected.clear()
	_protected_bytes = 0


func _completed(result: int, status: int, headers: PackedStringArray, body: PackedByteArray, request: HTTPRequest) -> void:
	if request != _request:
		return
	var batch := _in_flight
	_request = null
	request.queue_free()
	_in_flight = []
	_protected.clear()
	_protected_bytes = 0
	_last_http_status = status
	if _clock() > _request_deadline:
		_retry("request_timeout")
		return
	if result == HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
		_suspend("redirect")
		return
	if (status >= 300 and status < 400) or (status >= 400 and status < 500 and status not in [408, 413, 422, 429]):
		_suspend("http_%d" % status)
		return
	if result != HTTPRequest.RESULT_SUCCESS:
		if status == 413 or status == 422:
			_suspend("http_%d_unresolved" % status)
			return
		_retry("transport_%d" % result, _response.retry_after(headers) if status == 429 else 0.0)
		return
	if status == 202 and _response.matches_receipt(body.get_string_from_ascii(), batch.size()):
		for id: int in batch:
			_queue.remove(id)
		_dirty = true
		_delivered += batch.size()
		var now := _clock()
		for watch: Dictionary in _waiters.values():
			if not watch.failed and now <= watch.deadline and not _has_pending_through(watch.last):
				watch.complete = true
		_failures = 0
		_isolation_failures = 0
		_retry_at = 0.0
		_last_delivery = "accepted"
		_urgent = not _queue.ids(_owner).is_empty()
		return
	match status:
		408:
			_split_limit = maxi(1, ceili(batch.size() / 2.0))
			_retry("http_408")
		413, 422:
			_isolate(status, batch, _response.error_detail(body.get_string_from_utf8().strip_edges()))
		429:
			_retry("http_429", _response.retry_after(headers))
		_:
			if status >= 500 or status == 202 or status in range(200, 300):
				_retry("receipt_invalid" if status == 202 else "http_%d" % status)
			else:
				_suspend("http_%d" % status)


func _isolate(status: int, batch: Array[int], detail: Dictionary) -> void:
	var attributable: bool = _response.identifies_event(detail, batch.size()) if status == 422 \
		else detail.get("code") in ["body_too_large", "batch_too_large", "event_too_large"]
	_isolation_failures += 1
	if (status == 422 and not attributable) or _isolation_failures > MAX_ISOLATION_FAILURES:
		_suspend("http_%d_unresolved" % status)
		return
	_last_delivery = "http_%d" % status
	if batch.size() > 1:
		_split_limit = ceili(batch.size() / 2.0)
	elif attributable:
		_drop(batch[0], "server_rejected_%d" % status)
	else:
		_suspend("http_%d_unresolved" % status)
		return
	_failures = mini(1000000, _failures + 1)
	_retry_at = _clock() + 0.25
	_urgent = true


func _retry(reason: String, minimum: float = 0.0) -> void:
	_failures = mini(1000000, _failures + 1)
	var delay := minf(_config.retry_max_seconds, _config.retry_initial_seconds * pow(2.0, mini(24, _failures - 1)))
	_retry_at = _clock() + maxf(minimum, delay * _rng.randf_range(0.5, 1.0)) + (0.25 if minimum > 0.0 else 0.0)
	_urgent = true
	_last_delivery = reason
	_log_delivery()


func _suspend(reason: String) -> void:
	_suspended = true
	_failures = mini(1000000, _failures + 1)
	_last_delivery = reason
	_log_delivery()


func _log_delivery() -> void:
	if _config.logging_enabled and _clock() >= _next_log_at:
		_next_log_at = _clock() + 5.0
		print("Game Telemetry SDK delivery: ", _last_delivery)


func _drop(id: int, reason: String) -> void:
	var owner: String = _queue.rows[id].owner
	_queue.remove(id)
	_dropped += 1
	_drop_reasons[reason] = _drop_reasons.get(reason, 0) + 1
	_dirty = true
	if owner == _owner:
		for watch: Dictionary in _waiters.values():
			if id >= watch.first and id <= watch.last:
				watch.failed = true


func _evict_oldest() -> bool:
	for id: int in _queue.rows:
		if not _protected.has(id):
			_drop(id, "queue_capacity")
			return true
	return false


func _trim() -> void:
	while _queue.rows.size() > _config.max_queued_events or _queue.total_bytes > _config.max_queue_bytes:
		if not _evict_oldest():
			break


func _prune() -> void:
	var now := Time.get_unix_time_from_system()
	var earliest: float = now - _config.max_event_age_days * 86400.0
	var expired: Array[int] = []
	for id: int in _queue.rows:
		var enqueued: float = _queue.rows[id].time
		if (enqueued < earliest or enqueued > now + 86400.0) and not _protected.has(id):
			expired.append(id)
	for id: int in expired:
		_drop(id, "queue_expired")


func _restore() -> void:
	var saved: Dictionary = _store.load_snapshot()
	if saved.is_empty():
		return
	var malformed := false
	var now := Time.get_unix_time_from_system()
	var earliest: float = now - _config.max_event_age_days * 86400.0
	for owner: Variant in saved.identities:
		var identity: Variant = saved.identities[owner]
		if _is_owner(owner) and identity is String and identity.length() == 36:
			_identities[owner] = identity
		else:
			malformed = true
	for row: Variant in saved.rows:
		if row is not Array or row.size() != 3 or not _is_owner(row[0]) or row[1] is not float \
				or not is_finite(row[1]) or row[2] is not String or not row[2].begins_with("{") or not row[2].ends_with("}"):
			malformed = true
			continue
		var bytes: int = row[2].to_utf8_buffer().size()
		_queue.add(row[0], row[1], row[2], bytes)
		if row[1] < earliest or row[1] > now + 86400.0:
			_drop(_queue.sequence, "queue_expired")
		_trim()
	if malformed:
		_store.error = "queue_rows_invalid"
		_dirty = true


func _is_owner(value: Variant) -> bool:
	return value is String and _owner_pattern.search(value) != null


func _checkpoint() -> void:
	if _dirty and _consent and _config.persistence_enabled:
		_dirty = not _store.save_snapshot(_queue.snapshot(), _identities, _config.max_queue_bytes)
