extends RefCounted

var _receipt := RegEx.create_from_string('\\A[ \\t\\r\\n]*\\{[ \\t\\r\\n]*"accepted"[ \\t\\r\\n]*:[ \\t\\r\\n]*(0|[1-9][0-9]{0,3})[ \\t\\r\\n]*\\}[ \\t\\r\\n]*\\z')
var _field := RegEx.create_from_string('^events(?:\\[([0-9]{1,4})\\]|\\.([0-9]{1,4}))(?:[.\\[]|$)')
var _seconds := RegEx.create_from_string('\\A[0-9]+\\z')


func matches_receipt(body: String, count: int) -> bool:
	var match_result := _receipt.search(body)
	return match_result != null and match_result.get_string(1).to_int() == count


func error_detail(body: String) -> Dictionary:
	var json := JSON.new()
	if not body.begins_with("{") or json.parse(body) != OK:
		return {}
	var parsed: Variant = json.data
	if parsed is Dictionary and parsed.get("error") is Dictionary:
		return parsed.error
	return {}


func identifies_event(detail: Dictionary, count: int) -> bool:
	var fields: Variant = detail.get("fields")
	if fields is not Array or fields.is_empty():
		return false
	for field: Variant in fields:
		if field is not Dictionary or field.get("path") is not String:
			return false
		var found := _field.search(field.path)
		if found == null or (found.get_string(1) + found.get_string(2)).to_int() >= count:
			return false
	return true


func retry_after(headers: PackedStringArray) -> float:
	var minimum := 0.0
	for header: String in headers:
		var colon := header.find(":")
		if colon < 0 or header.left(colon).to_lower() != "retry-after":
			continue
		var value := header.substr(colon + 1).strip_edges()
		if _seconds.search(value) != null:
			minimum = maxf(minimum, value.to_float())
	return minimum
