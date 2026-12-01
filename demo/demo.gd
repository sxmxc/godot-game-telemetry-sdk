extends Control

var _layout: VBoxContainer
var _endpoint: LineEdit
var _project: LineEdit
var _key: LineEdit
var _unsafe: CheckBox
var _event_name: LineEdit
var _properties: TextEdit
var _count: SpinBox
var _message: Label
var _status: Label


func _ready() -> void:
	var scroll := ScrollContainer.new()
	add_child(scroll)
	scroll.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	scroll.add_child(margin)
	_layout = VBoxContainer.new()
	_layout.add_theme_constant_override("separation", 8)
	margin.add_child(_layout)

	_endpoint = _line("Full ingestion URL")
	_project = _line("Local project identifier")
	_key = _line("Ingestion key")
	_key.secret = true
	_unsafe = CheckBox.new()
	_unsafe.text = "Allow untrusted TLS certificates"
	_unsafe.button_pressed = GameTelemetrySDK.get_status().allow_untrusted_ssl
	_layout.add_child(_unsafe)
	_button(_layout, "Apply connection for this run", _apply)
	_layout.add_child(HSeparator.new())
	_event_name = _line("Event name")
	_event_name.text = "sample.observed"
	var property_label := Label.new()
	property_label.text = "Properties (JSON object)"
	_layout.add_child(property_label)
	_properties = TextEdit.new()
	_properties.custom_minimum_size.y = 100
	_properties.text = '{"attempt":1,"tags":["demo"]}'
	_layout.add_child(_properties)
	var event_buttons := _row()
	_button(event_buttons, "Track one", func() -> void: _track(1))
	_count = SpinBox.new()
	_count.min_value = 1
	_count.max_value = 1000
	_count.value = 5
	_count.suffix = "events"
	event_buttons.add_child(_count)
	_button(event_buttons, "Track multiple", func() -> void: _track(int(_count.value)))
	var run_buttons := _row()
	_button(run_buttons, "Start run", func() -> void: _report("Run " + GameTelemetrySDK.start_run()))
	_button(run_buttons, "End run", func() -> void: GameTelemetrySDK.end_run())
	_button(run_buttons, "Flush", _flush)
	_button(run_buttons, "Resume delivery", func() -> void: _report_result(GameTelemetrySDK.resume_delivery()))
	var controls := _row()
	_button(controls, "Enable", func() -> void: _report_result(GameTelemetrySDK.set_enabled(true)))
	_button(controls, "Disable", func() -> void: _report_result(GameTelemetrySDK.set_enabled(false)))
	_button(controls, "Grant consent", func() -> void: _report_result(GameTelemetrySDK.set_collection_consent(true)))
	var dialog := ConfirmationDialog.new()
	dialog.title = "Withdraw collection consent"
	dialog.dialog_text = "Clear pending telemetry and anonymous identities for every local destination?"
	dialog.confirmed.connect(func() -> void: _report_result(GameTelemetrySDK.set_collection_consent(false)))
	add_child(dialog)
	_button(controls, "Withdraw consent…", func() -> void: dialog.popup_centered())
	_message = Label.new()
	_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_layout.add_child(_message)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_layout.add_child(_status)
	var refresh := Timer.new()
	refresh.wait_time = 0.25
	refresh.timeout.connect(_refresh)
	add_child(refresh)
	refresh.start()
	_refresh()


func _line(label: String) -> LineEdit:
	var caption := Label.new()
	caption.text = label
	_layout.add_child(caption)
	var field := LineEdit.new()
	_layout.add_child(field)
	return field


func _row() -> HFlowContainer:
	var row := HFlowContainer.new()
	_layout.add_child(row)
	return row


func _button(parent: Control, label: String, action: Callable) -> void:
	var button := Button.new()
	button.text = label
	parent.add_child(button)
	button.pressed.connect(action)


func _apply() -> void:
	var overrides := {"allow_untrusted_ssl": _unsafe.button_pressed}
	if not (_endpoint.text.is_empty() and _project.text.is_empty() and _key.text.is_empty()):
		if _endpoint.text.is_empty() or _project.text.is_empty() or _key.text.is_empty():
			_report("Enter all three connection values, or leave them blank to use the selected configuration.")
			return
		overrides.merge({"endpoint": _endpoint.text, "project_identifier": _project.text, "ingestion_key": _key.text})
	if GameTelemetrySDK.configure(overrides):
		_key.clear()
		_report("Runtime configuration applied.")
	else:
		_report_result(false)


func _track(count: int) -> void:
	var json := JSON.new()
	if json.parse(_properties.text) != OK or json.data is not Dictionary:
		_report("Enter a valid JSON object.")
		return
	var accepted := 0
	for index in count:
		if GameTelemetrySDK.track(_event_name.text, json.data):
			accepted += 1
	_report("%d of %d accepted locally %s" % [accepted, count, GameTelemetrySDK.get_status().last_rejection])


func _flush() -> void:
	_report("Waiting up to 15 seconds for pending telemetry…")
	var drained := await GameTelemetrySDK.flush_and_wait(15.0)
	_report("Requested queue drained." if drained else "Requested queue did not drain. See delivery status.")


func _report_result(ok: bool) -> void:
	var status: Dictionary = GameTelemetrySDK.get_status()
	var detail: String = status.storage_error if status.last_rejection.is_empty() else status.last_rejection
	_report("Applied." if ok else ("Action failed. " + detail))


func _report(message: String) -> void:
	_message.text = message
	_refresh()


func _refresh() -> void:
	var state: Dictionary = GameTelemetrySDK.get_status()
	_status.text = "Configured %s  |  Enabled %s  |  Consent %s  |  Suspended %s\n" % [
		state.configured, state.enabled, state.consent, state.suspended]
	_status.text += "Pending %d  |  In flight %d  |  Isolated %d  |  Delivered %d  |  Dropped %d\n" % [
		state.pending, state.in_flight, state.isolated, state.delivered, state.dropped]
	_status.text += "Storage %d bytes  |  Failures %d  |  Retry %.1fs  |  HTTP %d  |  Untrusted TLS %s\n" % [
		state.persisted_bytes, state.consecutive_failures, state.retry_in_seconds, state.last_http_status, state.allow_untrusted_ssl]
	_status.text += "Delivery %s     Configuration %s     Storage %s\n" % [state.last_delivery, state.config_error, state.storage_error]
	_status.text += "Session %s     Run %s\nDrops %s" % [state.session_id, state.run_id, state.drop_reasons]
