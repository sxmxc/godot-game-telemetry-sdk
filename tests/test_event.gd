extends GutTest

const Event = preload("res://addons/game_telemetry_sdk/telemetry_event.gd")
const Config = preload("res://addons/game_telemetry_sdk/telemetry_config.gd")
const Response = preload("res://addons/game_telemetry_sdk/telemetry_response.gd")

var _event := Event.new()


func test_native_numeric_tokens_and_corrected_strings() -> void:
	assert_eq(JSON.stringify(9223372036854775807, "", false, true), "9223372036854775807")
	assert_eq(JSON.stringify(1.0, "", false, true), "1.0")
	var encoded := _make({
		"": [-(9223372036854775807) - 1, 9223372036854775807, 9007199254740993,
			1, 1.0, 1.2345678901234567, PackedByteArray([1, 0, 0, 0, 0, 0, 0, 0]).decode_double(0),
			1.7976931348623157e308, PackedByteArray([0, 0, 0, 0, 0, 0, 0, 128]).decode_double(0), true, false, null, {}, []],
		"🪼": "é" + String.chr(1) + String.chr(11) + "\\v\n",
	})
	assert_has(encoded, "wire")
	if encoded.has("wire"):
		assert_string_contains(encoded.wire, '"":[-9223372036854775808,9223372036854775807,9007199254740993,1,1.0')
		assert_string_contains(encoded.wire, ',-0.0,true,false,null,{},[]]')
		assert_string_contains(encoded.wire, ',5e-324,')
		assert_string_contains(encoded.wire, 'é\\u0001\\u000b\\\\v\\n')
		assert_gt(encoded.ascii_bytes, encoded.wire.to_utf8_buffer().size())


func test_ascii_accounting_and_float_bound() -> void:
	var encoded := _make({"é": "🪼" + String.chr(127)})
	var bytes: int = encoded.wire.to_utf8_buffer().size()
	assert_eq(encoded.ascii_bytes, bytes + (6 - 2) + (12 - 4) + (6 - 1))
	assert_eq(_make({"a": "x".repeat(256)}, {"max_event_bytes": 256}).error, "event_too_large")


func test_validation_and_backend_counting() -> void:
	var cycle := []
	cycle.append(cycle)
	assert_eq(_make({"cycle": cycle}).error, "cyclic_properties")
	cycle.clear()
	assert_eq(_make({"vector": Vector2.ZERO}).error, "unsupported_property")
	assert_eq(_make({1: "invalid"}).error, "invalid_property_key")
	assert_eq(_make({"bad": INF}).error, "nonfinite_property")
	assert_eq(_make({"bad": NAN}).error, "nonfinite_property")
	assert_eq(_make({"bad": ["x"]}, {"max_property_nodes": 2}).error, "property_limit")
	assert_eq(_make({"bad": ["x"]}, {"max_property_depth": 2}).error, "property_limit")
	assert_has(_make({"ok": ["x"]}, {"max_property_nodes": 3, "max_property_depth": 3}), "wire")
	var shared := ["x"]
	assert_has(_make({"shared": [shared, shared]}), "wire")


func test_event_identity_and_envelope_limits() -> void:
	var id_pattern := RegEx.create_from_string("^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$")
	var ids := {}
	for index in 32:
		var id := Event.uuid()
		assert_not_null(id_pattern.search(id))
		assert_false(ids.has(id))
		ids[id] = true
	assert_eq(Event.timestamp(0.25), "1970-01-01T00:00:00.250000Z")
	assert_eq(Event.timestamp(-2208988800.0), "1900-01-01T00:00:00.000000Z")
	assert_eq(Event.timestamp(10413792000.0), "")
	assert_eq(_event.make("　", {}, {}, 0.0, Config.defaults()).error, "invalid_event_name")
	assert_eq(_event.make("a".repeat(257), {}, {}, 0.0, Config.defaults()).error, "invalid_event_name")
	assert_eq(_event.make("sample", null, {}, 0.0, Config.defaults()).error, "invalid_properties")


func test_receipts_require_integer_token_and_exact_count() -> void:
	var response := Response.new()
	assert_true(response.matches_receipt(" { \"accepted\" : 2 }\n", 2))
	for invalid: String in ['{"accepted":2.0}', '{"accepted":2e0}', '{"accepted":02}', '{"accepted":"2"}',
			'{"accepted":1}', '{"accepted":true}', '{"accepted":2,"accepted":2}', '{}', 'bad']:
		assert_false(response.matches_receipt(invalid, 2), invalid)
	assert_eq(response.retry_after(["Retry-After: 2", "retry-after: 120", "Retry-After: 500x"]), 120.0)
	assert_true(response.identifies_event({"fields": [{"path": "events[1].properties"}]}, 2))
	assert_false(response.identifies_event({"fields": [{"path": "events[2]"}]}, 2))
	assert_false(response.identifies_event({"fields": [{"path": "events"}]}, 2))


func test_config_validation_is_typed_and_exact() -> void:
	var config := Config.defaults()
	config.enabled = true
	assert_eq(Config.validate(config), "missing_destination")
	config.merge({"endpoint": "http://localhost:8081/v1/events", "ingestion_key": "fixture", "project_identifier": "test"}, true)
	assert_eq(Config.validate(config), "")
	assert_false(Config.destination(config).contains("fixture"))
	config.endpoint += "/"
	assert_eq(Config.validate(config), "endpoint")
	config.endpoint = "http://localhost:0/v1/events"
	assert_eq(Config.validate(config), "endpoint")
	config.flush_interval = INF
	assert_eq(Config.validate(config), "flush_interval")
	config.flush_interval = 1.0
	config.ingestion_key = "line\nbreak"
	assert_eq(Config.validate(config), "endpoint")
	config.endpoint = "http://localhost/v1/events"
	assert_eq(Config.validate(config), "ingestion_key")


func _make(properties: Dictionary, overrides: Dictionary = {}) -> Dictionary:
	var settings := Config.defaults()
	settings.merge(overrides, true)
	return _event.make("sample", properties, {}, 0.25, settings)

