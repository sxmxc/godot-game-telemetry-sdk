extends RefCounted

const Store = preload("res://addons/game_telemetry_sdk/telemetry_store.gd")
const PREFIX := '{"events":['
const SUFFIX := ']}'
const ENVELOPE_BYTES := 13

var rows: Dictionary = {}
var owners: Dictionary = {}
var bytes_by_owner: Dictionary = {}
var total_bytes := 0
var sequence := 0


func add(owner: String, enqueued: float, wire: String, wire_bytes: int) -> void:
	sequence += 1
	var row := {"owner": owner, "time": enqueued, "wire": wire, "bytes": wire_bytes}
	row.make_read_only()
	rows[sequence] = row
	if not owners.has(owner):
		owners[owner] = {}
		bytes_by_owner[owner] = 0
	owners[owner][sequence] = true
	bytes_by_owner[owner] += wire_bytes + 1
	total_bytes += wire_bytes + Store.RECORD_OVERHEAD


func remove(id: int) -> void:
	var row: Dictionary = rows[id]
	var owner: String = row.owner
	rows.erase(id)
	owners[owner].erase(id)
	bytes_by_owner[owner] -= row.bytes + 1
	total_bytes -= row.bytes + Store.RECORD_OVERHEAD
	if owners[owner].is_empty():
		owners.erase(owner)
		bytes_by_owner.erase(owner)


func rotate(from_owner: String, to_owner: String) -> void:
	if not owners.has(from_owner):
		return
	for id: int in owners[from_owner]:
		var row: Dictionary = rows[id].duplicate()
		row.owner = to_owner
		row.make_read_only()
		rows[id] = row
	owners.erase(from_owner)
	bytes_by_owner[to_owner] = bytes_by_owner.get(to_owner, 0) + bytes_by_owner[from_owner]
	bytes_by_owner.erase(from_owner)
	# Reindex the combined destination in original enqueue order.
	var combined := {}
	for id: int in rows:
		if rows[id].owner == to_owner:
			combined[id] = true
	owners[to_owner] = combined


func ids(owner: String) -> Dictionary:
	return owners.get(owner, {})


func first(owner: String) -> int:
	for id: int in ids(owner):
		return id
	return 0


func batch(owner: String, count_limit: int, byte_limit: int) -> Array[int]:
	var result: Array[int] = []
	var size := ENVELOPE_BYTES - 1
	for id: int in ids(owner):
		size += rows[id].bytes + 1
		if size > byte_limit:
			break
		result.append(id)
		if result.size() >= count_limit:
			break
	return result


func body(ids_to_send: Array[int]) -> PackedByteArray:
	var events := PackedStringArray()
	for id: int in ids_to_send:
		events.append(rows[id].wire)
	return (PREFIX + ",".join(events) + SUFFIX).to_utf8_buffer()


func snapshot() -> Array:
	var records := []
	for row: Dictionary in rows.values():
		records.append([row.owner, row.time, row.wire])
	return records
