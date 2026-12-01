extends RefCounted

const METADATA := ["player_id", "session_id", "run_id", "version", "balance_revision", "platform", "environment", "source"]
const WHITESPACE := "^[\\s\\p{Z}\\x{0085}\\x{001c}-\\x{001f}]*$"
const CONTROL := "\\\\.|[\\x00-\\x1f]"
const MIN_TIME := -2208988800
const MAX_TIME := 10413792000

var _whitespace := RegEx.create_from_string(WHITESPACE)
var _controls := RegEx.create_from_string(CONTROL)
var _non_ascii := RegEx.create_from_string("[^\\x00-\\x7e]+")
var _parts := PackedStringArray()
var _ancestors: Array = []
var _nodes := 0
var _ascii_bytes := 0
var _byte_limit := 0
var _depth_limit := 0
var _node_limit := 0
var _error := ""


static func uuid() -> String:
	var bytes := Crypto.new().generate_random_bytes(16)
	if bytes.size() != 16:
		return ""
	bytes[6] = (bytes[6] & 15) | 64
	bytes[8] = (bytes[8] & 63) | 128
	var hex := bytes.hex_encode()
	return "%s-%s-%s-%s-%s" % [hex.substr(0, 8), hex.substr(8, 4), hex.substr(12, 4),
		hex.substr(16, 4), hex.substr(20, 12)]


static func timestamp(now: float) -> String:
	if not is_finite(now) or now < MIN_TIME or now >= MAX_TIME:
		return ""
	var seconds := floori(now)
	return "%s.%06dZ" % [Time.get_datetime_string_from_unix_time(seconds), floori((now - seconds) * 1000000.0)]


static func metadata_valid(value: Variant) -> bool:
	return value == null or (value is String and not value.is_empty() and value.length() <= 256)


func make(event_name: Variant, properties: Variant, metadata: Dictionary, now: float, settings: Dictionary) -> Dictionary:
	if event_name is not String or not metadata_valid(event_name) or _whitespace.search(event_name) != null:
		return {"error": "invalid_event_name"}
	if properties is not Dictionary:
		return {"error": "invalid_properties"}
	var id := uuid()
	var occurred := timestamp(now)
	if id.is_empty() or occurred.is_empty():
		return {"error": "event_identity_unavailable"}
	var envelope := {"event_id": id, "event_name": event_name, "timestamp": occurred}
	envelope.merge(metadata)
	_parts.clear()
	_ancestors.clear()
	_nodes = 0
	_ascii_bytes = 0
	_error = ""
	_byte_limit = settings.max_event_bytes
	_depth_limit = settings.max_property_depth
	_node_limit = settings.max_property_nodes
	_append("{")
	for key: String in envelope:
		_string(key)
		_append(":")
		if envelope[key] == null:
			_append("null")
		else:
			_string(envelope[key])
		_append(",")
	_append('"properties":')
	_value(properties, 1)
	_append("}")
	return {"wire": "".join(_parts), "ascii_bytes": _ascii_bytes} if _error.is_empty() else {"error": _error}


func _append(token: String, size: int = -1) -> void:
	if not _error.is_empty():
		return
	_ascii_bytes += token.length() if size < 0 else size
	if _ascii_bytes > _byte_limit:
		_error = "event_too_large"
		return
	_parts.append(token)


func _string(value: String) -> void:
	if not _error.is_empty():
		return
	if value.length() + 2 > _byte_limit - _ascii_bytes:
		_error = "event_too_large"
		return
	var token := JSON.stringify(value)
	# Some Godot releases emit a non-JSON vertical-tab escape and literal C0 controls.
	var corrected := PackedStringArray()
	var offset := 0
	for piece: RegExMatch in _controls.search_all(token):
		var original := piece.get_string()
		if original.length() == 1 or original == "\\v":
			corrected.append(token.substr(offset, piece.get_start() - offset))
			corrected.append("\\u%04x" % (11 if original == "\\v" else original.unicode_at(0)))
			offset = piece.get_end()
	if offset > 0:
		corrected.append(token.substr(offset))
		token = "".join(corrected)
	var size := token.length()
	for span: RegExMatch in _non_ascii.search_all(token):
		for offset_in_token in range(span.get_start(), span.get_end()):
			size += 11 if token.unicode_at(offset_in_token) > 0xffff else 5
		if size + _ascii_bytes > _byte_limit:
			break
	_append(token, size)


func _value(value: Variant, depth: int) -> void:
	if not _error.is_empty():
		return
	_nodes += 1
	if _nodes > _node_limit or depth > _depth_limit:
		_error = "property_limit"
		return
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT:
			_append(JSON.stringify(value))
		TYPE_FLOAT:
			if not is_finite(value):
				_error = "nonfinite_property"
				return
			# Backend binary64 formatting can choose a different decimal representation.
			var token := JSON.stringify(value, "", false, true)
			if value == 0.0:
				var bits := PackedByteArray()
				bits.resize(8)
				bits.encode_double(0, value)
				if bits[7] == 128:
					token = "-0.0"
			_append(token, maxi(token.length(), 26))
		TYPE_STRING:
			_string(value)
		TYPE_ARRAY, TYPE_DICTIONARY:
			_container(value, depth)
		_:
			_error = "unsupported_property"


func _container(value: Variant, depth: int) -> void:
	for ancestor: Variant in _ancestors:
		if is_same(ancestor, value):
			_error = "cyclic_properties"
			return
	_ancestors.append(value)
	var object := value is Dictionary
	_append("{" if object else "[")
	var first := true
	for item: Variant in value:
		if not _error.is_empty():
			break
		if not first:
			_append(",")
		first = false
		if object:
			if item is not String:
				_error = "invalid_property_key"
				break
			_string(item)
			_append(":")
			_value(value[item], depth + 1)
		else:
			_value(item, depth + 1)
	_append("}" if object else "]")
	_ancestors.pop_back()
