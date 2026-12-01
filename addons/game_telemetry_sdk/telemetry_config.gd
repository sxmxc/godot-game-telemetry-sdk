extends RefCounted

const PATH_SETTING := "GameTelemetrySDK/config/path"
const DEFAULT_PATH := "res://addons/game_telemetry_sdk/telemetry.cfg"
const SECTIONS := {
	"connection": {"endpoint": "", "project_identifier": "", "ingestion_key": "", "allow_untrusted_ssl": false},
	"collection": {"enabled": false, "environment": "development", "source": "human",
		"anonymous_identity": true, "session_enabled": true, "version_override": "", "balance_revision": ""},
	"delivery": {"batch_size": 100, "flush_interval": 5.0, "request_timeout": 20.0,
		"max_batch_bytes": 524288, "max_event_bytes": 32768, "max_property_depth": 12,
		"max_property_nodes": 1000, "retry_initial_seconds": 1.0, "retry_max_seconds": 60.0},
	"persistence": {"persistence_enabled": true, "max_queued_events": 10000,
		"max_queue_bytes": 10485760, "max_event_age_days": 7},
	"debug": {"logging_enabled": false},
}
const INTEGER_BOUNDS := {
	"batch_size": [1, 2000], "max_batch_bytes": [1024, 8388608], "max_event_bytes": [256, 524288],
	"max_property_depth": [1, 40], "max_property_nodes": [1, 10000],
	"max_queued_events": [1, 100000], "max_queue_bytes": [256, 67108864], "max_event_age_days": [1, 3650],
}
const URL_PATTERN := "^https?://(?:[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?|\\[[0-9A-Fa-f:.]+\\])(?::([0-9]{1,5}))?/v1/events$"
const KEY_PATTERN := "^[A-Za-z0-9._~+/-]+={0,2}$"


static func defaults() -> Dictionary:
	var result := {}
	for section: Dictionary in SECTIONS.values():
		result.merge(section)
	return result


static func read() -> Dictionary:
	var path: Variant = ProjectSettings.get_setting_with_override(PATH_SETTING) \
		if ProjectSettings.has_setting(PATH_SETTING) else DEFAULT_PATH
	if path is not String or path.is_empty():
		return {"error": "invalid_config_path"}
	var file := ConfigFile.new()
	var result := file.load(path)
	if result != OK:
		return {"error": "missing_config" if result == ERR_FILE_NOT_FOUND else "unreadable_config"}
	var values := defaults()
	for section: String in file.get_sections():
		if not SECTIONS.has(section):
			return {"error": "unknown_config_section"}
		for key: String in file.get_section_keys(section):
			var setting := "persistence_enabled" if section == "persistence" and key == "enabled" else key
			if not SECTIONS[section].has(setting):
				return {"error": "unknown_config_key"}
			values[setting] = file.get_value(section, key)
	var error := validate(values)
	return {"values": values} if error.is_empty() else {"error": error}


static func validate(values: Dictionary) -> String:
	var expected := defaults()
	for key: Variant in values:
		if key is not String or not expected.has(key):
			return "unknown_config_key"
		var value: Variant = values[key]
		if expected[key] is float:
			if (value is not float and value is not int) or not is_finite(value) \
					or value < 0.01 or value > 86400:
				return key
		elif typeof(value) != typeof(expected[key]):
			return key
		elif INTEGER_BOUNDS.has(key):
			if value < INTEGER_BOUNDS[key][0] or value > INTEGER_BOUNDS[key][1]:
				return key
		elif value is String and value.length() > (4096 if key in ["ingestion_key", "endpoint"] else 256):
			return key
	if values.retry_max_seconds < values.retry_initial_seconds:
		return "retry_max_seconds"
	if not values.endpoint.is_empty():
		var url := RegEx.create_from_string(URL_PATTERN).search(values.endpoint)
		if url == null or url.get_end() != values.endpoint.length():
			return "endpoint"
		var port := url.get_string(1)
		if not port.is_empty() and (port.to_int() < 1 or port.to_int() > 65535):
			return "endpoint"
	if not values.ingestion_key.is_empty():
		var key_match := RegEx.create_from_string(KEY_PATTERN).search(values.ingestion_key)
		if key_match == null or key_match.get_end() != values.ingestion_key.length():
			return "ingestion_key"
	if values.project_identifier != values.project_identifier.strip_edges():
		return "project_identifier"
	if values.enabled and not has_destination(values):
		return "missing_destination"
	return ""


static func has_destination(values: Dictionary) -> bool:
	return not (values.endpoint.is_empty() or values.project_identifier.is_empty() or values.ingestion_key.is_empty())


static func destination(values: Dictionary) -> String:
	if not has_destination(values):
		return ""
	return JSON.stringify([values.endpoint, values.project_identifier, values.ingestion_key.sha256_text()]).sha256_text()


static func rate_scope(values: Dictionary) -> String:
	return JSON.stringify([values.endpoint, values.project_identifier]).sha256_text() if has_destination(values) else ""
