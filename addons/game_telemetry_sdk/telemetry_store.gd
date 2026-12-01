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
var _writer := PacketPeerUDP.new()
var error := ""
var persisted_bytes := 0


func open() -> bool:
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
	# The OS holds this loopback-only reservation for the lifetime of the writer.
	# Native process inspection on some platforms can only see child processes.
	var canonical := ProjectSettings.globalize_path(path).replace("\\", "/").simplify_path()
	if OS.get_name() in ["Windows", "macOS"]:
		canonical = canonical.to_lower()
	var port := 20000 + canonical.sha256_buffer().decode_u32(0) % 28000
	if _writer.bind(port, "127.0.0.1", 4096) != OK:
		error = "storage_in_use"
		return false
	_measure()
	return true


func close() -> void:
	_writer.close()


func writable() -> bool:
	return _writer.is_bound()


func opted_out() -> bool:
	return not writable() or directory.file_exists(OPT_OUT) or directory.dir_exists(OPT_OUT)


func deny() -> bool:
	if not writable():
		return false
	if not opted_out():
		var marker := FileAccess.open(directory.get_current_dir().path_join(OPT_OUT), FileAccess.WRITE)
		if marker == null:
			error = "consent_write_failed"
			return false
		marker.close()
	return true


func allow() -> bool:
	if not writable() or not erase():
		return false
	if opted_out() and directory.remove(OPT_OUT) != OK:
		error = "consent_write_failed"
		return false
	error = ""
	return true


func erase() -> bool:
	if not writable():
		return false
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


func save_snapshot(rows: Array, identities: Dictionary, max_bytes: int) -> bool:
	if not writable() or opted_out():
		return false
	var bytes := var_to_bytes({"format": FORMAT, "rows": rows, "identities": identities})
	if bytes.size() + 32 > max_bytes + HEADER_ALLOWANCE:
		error = "queue_checkpoint_too_large"
		return false
	var file := FileAccess.open(directory.get_current_dir().path_join(TEMP), FileAccess.WRITE)
	if file == null:
		error = "queue_checkpoint_open_failed"
		return false
	var ok := file.store_buffer(_digest(bytes)) and file.store_buffer(bytes)
	file.flush()
	ok = ok and file.get_error() == OK
	file.close()
	if not ok or directory.rename(TEMP, STATE) != OK:
		error = "queue_checkpoint_failed"
		_measure()
		return false
	persisted_bytes = bytes.size() + 32
	if error not in ["queue_recovered_from_temp", "queue_checksum_invalid", "queue_format_invalid",
			"queue_file_size_invalid", "queue_rows_invalid"]:
		error = ""
	return true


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
