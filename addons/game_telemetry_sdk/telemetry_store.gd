extends RefCounted

const FORMAT := "telemetry-queue-1"
const STATE := "queue.bin"
const TEMP := "queue.tmp"
const OPT_OUT := "opt-out"
const MAX_IDENTITIES := 128
const HEADER_ALLOWANCE := 24576
const ABSOLUTE_FILE_LIMIT := 67108864 + HEADER_ALLOWANCE
const RECORD_OVERHEAD := 128

var directory: DirAccess
var _writer_ports: Array[PacketPeerUDP] = []
var error := ""
var persisted_bytes := 0
var _checkpoint_thread: Thread
var _checkpoint_policy := ""


func open(reserve_queue: bool = true) -> bool:
	if OS.has_feature("web"):
		error = "web_delivery_unavailable"
		return false
	var path := "user://telemetry"
	if DirAccess.make_dir_recursive_absolute(path) != OK:
		error = "storage_directory_unavailable"
		return false
	directory = DirAccess.open(path)
	if directory == null:
		error = "storage_directory_unavailable"
		return false
	if not reserve_queue or writable():
		return true
	# Every pair from the same three ports intersects. Two reservations provide
	# exclusive ownership even when an unrelated local socket occupies one port.
	var canonical := ProjectSettings.globalize_path(path).replace("\\", "/").simplify_path()
	if OS.get_name() in ["Windows", "macOS"]:
		canonical = canonical.to_lower()
	var digest := canonical.sha256_buffer()
	for index in 3:
		var port := 12000 + index * 8000 + digest.decode_u32(index * 4) % 7000
		var reservation := PacketPeerUDP.new()
		if reservation.bind(port, "127.0.0.1", 4096) == OK:
			_writer_ports.append(reservation)
			if writable():
				_measure()
				error = ""
				return true
	close()
	error = "storage_in_use"
	return false


func close() -> void:
	finish_snapshot(true)
	for reservation: PacketPeerUDP in _writer_ports:
		reservation.close()
	_writer_ports.clear()


func writable() -> bool:
	return _writer_ports.size() >= 2


func opted_out() -> bool:
	return not policy().begins_with("allow")


func policy() -> String:
	if directory == null or directory.dir_exists(OPT_OUT):
		return "deny"
	if not directory.file_exists(OPT_OUT):
		return "allow"
	var file := FileAccess.open(directory.get_current_dir().path_join(OPT_OUT), FileAccess.READ)
	if file == null or file.get_length() != 38:
		return "deny"
	var value := file.get_buffer(38).get_string_from_ascii()
	if not value.substr(6).is_valid_hex_number():
		return "deny"
	return value if value.begins_with("allow:") or value.begins_with("deny::") else "deny"


func deny() -> bool:
	if directory == null:
		return false
	var generation := Crypto.new().generate_random_bytes(16).hex_encode()
	return _write_policy("deny::" + generation)


func allow() -> bool:
	if directory == null:
		return false
	if not opted_out():
		return true
	if not erase_for_privacy():
		return false
	var generation := policy().substr(6)
	if generation.length() != 32:
		generation = Crypto.new().generate_random_bytes(16).hex_encode()
	return _write_policy("allow:" + generation)


func _write_policy(value: String) -> bool:
	var temporary := "consent-%d.tmp" % OS.get_process_id()
	var file := FileAccess.open(directory.get_current_dir().path_join(temporary), FileAccess.WRITE)
	if file != null:
		var saved := file.store_string(value)
		file.flush()
		saved = saved and file.get_error() == OK
		file.close()
		if saved and directory.rename(temporary, OPT_OUT) == OK:
			error = ""
			return true
		directory.remove(temporary)
	error = "consent_write_failed"
	return false


func erase_for_privacy() -> bool:
	if directory == null:
		return false
	if writable():
		return erase()
	if not (directory.file_exists(STATE) or directory.file_exists(TEMP) \
			or directory.dir_exists(STATE) or directory.dir_exists(TEMP)):
		return true
	if not open():
		error = "queue_delete_pending"
		return false
	var ok := erase()
	close()
	return ok


func erase() -> bool:
	if not writable():
		return false
	finish_snapshot(true)
	var ok := true
	for name: String in [STATE, TEMP]:
		if (directory.file_exists(name) or directory.dir_exists(name)) and directory.remove(name) != OK:
			ok = false
	_measure()
	error = "" if ok else "queue_delete_failed"
	return ok


func load_snapshot() -> Dictionary:
	if not writable() or opted_out():
		return {}
	var snapshot := _read(STATE)
	if snapshot.is_empty() and directory.file_exists(TEMP):
		snapshot = _read(TEMP)
		if not snapshot.is_empty():
			error = "queue_recovered_from_temp"
			if directory.rename(TEMP, STATE) != OK:
				error = "queue_recovery_write_failed"
			_measure()
			return snapshot
	if directory.file_exists(TEMP) and directory.remove(TEMP) != OK:
		error = "queue_temp_cleanup_failed"
	_measure()
	return snapshot


func _read(name: String) -> Dictionary:
	if not directory.file_exists(name):
		return {}
	var file := FileAccess.open(directory.get_current_dir().path_join(name), FileAccess.READ)
	if file == null:
		error = "queue_read_failed"
		return {}
	var length := file.get_length()
	if length < 32 or length > ABSOLUTE_FILE_LIMIT:
		error = "queue_file_size_invalid"
		return {}
	var digest := file.get_buffer(32)
	var bytes := file.get_buffer(length - 32)
	if bytes.size() != length - 32 or _digest(bytes) != digest:
		error = "queue_checksum_invalid"
		return {}
	var value: Variant = bytes_to_var(bytes)
	if value is not Dictionary or value.get("format") != FORMAT or value.get("rows") is not Array \
			or value.get("identities") is not Dictionary or value.identities.size() > MAX_IDENTITIES \
			or value.rows.size() > 100000:
		error = "queue_format_invalid"
		return {}
	return value


func busy() -> bool:
	return _checkpoint_thread != null


func start_snapshot(rows: Array, identities: Dictionary, max_bytes: int) -> bool:
	if busy() or not writable() or opted_out():
		return false
	var thread := Thread.new()
	_checkpoint_policy = policy()
	var path := directory.get_current_dir().path_join(TEMP)
	if thread.start(_write_temp.bind(path, rows, identities, max_bytes)) != OK:
		error = "queue_checkpoint_start_failed"
		return false
	_checkpoint_thread = thread
	return true


# The main thread owns publication. The worker only writes a complete temporary snapshot.
func finish_snapshot(wait: bool = false) -> bool:
	if not busy() or (not wait and _checkpoint_thread.is_alive()):
		return true
	var result: int = _checkpoint_thread.wait_to_finish()
	_checkpoint_thread = null
	if not _checkpoint_policy.begins_with("allow") or policy() != _checkpoint_policy:
		directory.remove(TEMP)
		return true
	if result <= 0 or directory.rename(TEMP, STATE) != OK:
		error = "queue_checkpoint_failed"
		_measure()
		return false
	persisted_bytes = result
	if error not in ["queue_recovered_from_temp", "queue_checksum_invalid", "queue_format_invalid",
			"queue_file_size_invalid", "queue_rows_invalid"]:
		error = ""
	return true


func _write_temp(path: String, rows: Array, identities: Dictionary, max_bytes: int) -> int:
	var records: Array = []
	records.resize(rows.size())
	for index in rows.size():
		var row: Dictionary = rows[index]
		records[index] = [row.owner, row.time, row.wire]
	var bytes := var_to_bytes({"format": FORMAT, "rows": records, "identities": identities})
	if bytes.size() + 32 > max_bytes + HEADER_ALLOWANCE:
		return 0
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return 0
	var ok := file.store_buffer(_digest(bytes)) and file.store_buffer(bytes)
	file.flush()
	ok = ok and file.get_error() == OK
	file.close()
	return bytes.size() + 32 if ok else 0


func _measure() -> void:
	persisted_bytes = 0
	for name: String in [STATE, TEMP]:
		if directory.file_exists(name):
			var file := FileAccess.open(directory.get_current_dir().path_join(name), FileAccess.READ)
			if file != null:
				persisted_bytes += file.get_length()


func _digest(bytes: PackedByteArray) -> PackedByteArray:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():
		context.update(bytes)
	return context.finish()
