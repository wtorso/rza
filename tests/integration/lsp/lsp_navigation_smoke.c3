module rza_tests;

import std::collections::object;
import std::core::dstring;
import std::io;
import std::os::process;

char[1048576] navigation_source_buf;

fn String position_request(String method, int id, String uri, int line, int character) {
	DString out = dstring::temp(`{"jsonrpc":"2.0","id":`);
	out.appendf("%d", id);
	out.append_string(`,"method":`);
	json_string(&out, method);
	out.append_string(`,"params":{"textDocument":{"uri":`);
	json_string(&out, uri);
	out.append_string(`},"position":{"line":`);
	out.appendf("%d", line);
	out.append_string(`,"character":`);
	out.appendf("%d", character);
	out.append_string("}}}");
	return out.str_view();
}

fn Object*? position_call(
	Process* child,
	String method,
	int id,
	String uri,
	int line,
	int character
) {
	String request = position_request(method, id, uri, line, character);
	return lsp_call_json(child, request);
}

fn long object_int(Object* object, String key) {
	Object*? value = object.get(key);
	if (catch value) return -1;
	return value.is_int() ? (long)value.i : -1;
}

fn bool location_matches(Object* response, String uri, int line, int start, int end) {
	Object* result = response.get("result") ?? null;
	if (result == null || result.is_null()) return false;
	Object* actual_uri = result.get("uri") ?? null;
	if (actual_uri == null || !actual_uri.is_string() || actual_uri.s != uri) return false;
	Object* range = result.get("range") ?? null;
	if (range == null) return false;
	Object* start_pos = range.get("start") ?? null;
	Object* end_pos   = range.get("end") ?? null;
	if (start_pos == null || end_pos == null) return false;
	return object_int(
		start_pos,
		"line"
	) == line && object_int(
		start_pos,
		"character"
	) == start && object_int(end_pos, "line") == line && object_int(end_pos, "character") == end;
}

fn String hover_markdown(Object* response) {
	Object* result = response.get("result") ?? null;
	if (result == null || result.is_null()) return "";
	Object* contents = result.get("contents") ?? null;
	if (contents == null) return "";
	return contents.get_string("value") ?? "";
}

fn int? navigation_hover_definition_checks(Process* child) {
	char[] data      = read_file("examples/ring_buffer.rza", navigation_source_buf[..])!;
	Object* response = lsp_call_json(child, change_message((String)data, 2))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "navigation ring document")) {
		return 1;
	}
	response = position_call(child, "textDocument/hover", 90, GOOD_URI, 3, 8)!;
	String markdown = hover_markdown(response);
	if (!expect(markdown.contains("Ring") && markdown.contains("40"), "layout hover")) return 1;
	response = position_call(child, "textDocument/definition", 91, GOOD_URI, 5, 18)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 7, 11), "layout definition")) return 1;
	response = position_call(child, "textDocument/definition", 92, GOOD_URI, 22, 29)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 27, 32), "field definition")) return 1;
	response = position_call(child, "textDocument/hover", 93, GOOD_URI, 8, 5)!;
	markdown = hover_markdown(response);
	if (!expect(
		markdown.contains("Slot[4]") && markdown.contains("32"),
		"mediator hover"
	)) return 1;
	response = position_call(child, "textDocument/definition", 94, GOOD_URI, 77, 6)!;
	if (!expect(location_matches(response, GOOD_URI, 21, 5, 9), "procedure definition")) return 1;
	response = position_call(child, "textDocument/hover", 95, GOOD_URI, 8, 0)!;
	if (!expect(response.get("result")!.is_null(), "unknown hover")) return 1;
	response = position_call(child, "textDocument/hover", 96, GOOD_URI, 999, 0)!;
	if (!expect(response.get("result")!.is_null(), "position outside document")) return 1;
	return 0;
}

fn int? navigation_document_switch_checks(Process* child) {
	Object* response = lsp_call_json(child, open_message(BAD_URI, LAYOUT_TEXT, 3))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "second navigation document")) {
		return 1;
	}
	response = position_call(child, "textDocument/hover", 97, GOOD_URI, 3, 8)!;
	if (!expect(hover_markdown(response)
		.contains("Ring"), "first document model restored")) return 1;
	response = position_call(child, "textDocument/hover", 98, BAD_URI, 0, 8)!;
	if (!expect(hover_markdown(response).contains("Value"), "second document model")) return 1;
	return 0;
}

const String ISSUER_HOVER_TEXT = "cav local, field\n"
	"res x, local, 8\n"
	"med x_m, x, field\n"
	"decay local\n"
	"ret\n";

fn int? navigation_hover_metadata_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(ISSUER_HOVER_TEXT, 3))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "issuer hover document")) return 1;
	response = position_call(child, "textDocument/hover", 99, GOOD_URI, 2, 5)!;
	if (!expect(hover_markdown(response)
		.contains("issuer frame `field`"), "mediator issuer hover")) return 1;
	DString name = dstring::temp();
	for (int i = 0; i < 300; i++) name.append_char('A');
	DString text = dstring::temp();
	text.appendf("layout %s: value:i64\n", name.str_view());
	text.appendf("res x, field, %s\n", name.str_view());
	text.append_string("med x_m, x, field\nret\n");
	response = lsp_call_json(child, change_message(text.str_view(), 4))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "long layout document")) return 1;
	response = position_call(child, "textDocument/hover", 100, GOOD_URI, 1, 5)!;
	String markdown = hover_markdown(response);
	bool clipped    = markdown.contains(
		name.str_view()[:256]
	) && !markdown.contains(name.str_view());
	if (!expect(clipped, "cell summary clips layout name")) return 1;
	return 0;
}

fn int? navigation_view_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(VIEW_REF_TEXT, 40))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "view navigation document")) return 1;
	response = position_call(child, "textDocument/definition", 150, GOOD_URI, 2, 15)!;
	if (!expect(location_matches(response, GOOD_URI, 1, 4, 9), "view source definition")) {
		return 1;
	}
	response = position_call(child, "textDocument/definition", 151, GOOD_URI, 3, 16)!;
	if (!expect(location_matches(response, GOOD_URI, 2, 5, 12), "nested view definition")) {
		return 1;
	}
	response = position_call(child, "textDocument/hover", 152, GOOD_URI, 3, 6)!;
	String markdown = hover_markdown(response);
	if (!expect(markdown.contains("view nested_m") && markdown.contains("raw_v_m") &&
			markdown.contains("4"), "view hover")) return 1;
	return 0;
}

const String VALUE_NAV_TEXT = "comptime BASE:i64 = 40\n"
	"comptime ANSWER:i64 = BASE + 2\n"
	"mov first, 1\n"
	"add second, first, 1\n"
	"print second\n"
	"proc local:\n"
	"    mov first, 9\n"
	"    print first\n"
	"    ret\n"
	"jmp loop(second)\n"
	"loop(current):\n"
	"print current\n"
	"ret\n";

fn int? navigation_value_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(VALUE_NAV_TEXT, 60))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "value navigation document")) return 1;
	response = position_call(child, "textDocument/definition", 170, GOOD_URI, 4, 8)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 4, 10),
			"runtime value definition")) return 1;
	response = position_call(child, "textDocument/definition", 171, GOOD_URI, 1, 23)!;
	if (!expect(location_matches(response, GOOD_URI, 0, 9, 13),
			"comptime value definition")) return 1;
	response = position_call(child, "textDocument/hover", 172, GOOD_URI, 1, 10)!;
	String markdown = hover_markdown(response);
	if (!expect(markdown.contains("ANSWER") && markdown.contains("i64") &&
			markdown.contains("42"), "comptime folded hover")) return 1;
	response = position_call(child, "textDocument/definition", 173, GOOD_URI, 11, 8)!;
	if (!expect(location_matches(response, GOOD_URI, 10, 5, 12),
			"block parameter definition")) return 1;
	response = position_call(child, "textDocument/definition", 174, GOOD_URI, 7, 12)!;
	if (!expect(location_matches(response, GOOD_URI, 6, 8, 13),
			"procedure local value definition")) return 1;
	response = position_call(child, "textDocument/definition", 175, GOOD_URI, 9, 10)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 4, 10),
			"block argument definition")) return 1;
	return 0;
}

const String PROC_VALUE_TEXT = "res input, field, 8\n"
	"res output, field, 8\n"
	"med input_m, input, field\n"
	"med output_m, output, field\n"
	"mov a, 40\n"
	"mov b, 2\n"
	"mov next, 99\n"
	"proc add(a, b)(input_m:ro, output_m:rw):\n"
	"    add sum, a, b\n"
	"    ret sum\n"
	"proc other(a):\n"
	"    mov result, a\n"
	"    print result\n"
	"    ret\n"
	"call result, add(a, b)\n"
	"print result\n"
	"print a\n"
	"ret\n";

fn int? navigation_procedure_value_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(PROC_VALUE_TEXT, 65))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "procedure value document")) return 1;
	response = position_call(child, "textDocument/definition", 176, GOOD_URI, 8, 13)!;
	if (!expect(location_matches(response, GOOD_URI, 7, 9, 10),
			"formal definition from body")) return 1;
	response = position_call(child, "textDocument/definition", 177, GOOD_URI, 14, 17)!;
	if (!expect(location_matches(response, GOOD_URI, 7, 9, 10),
			"formal definition from call argument")) return 1;
	response = position_call(child, "textDocument/definition", 178, GOOD_URI, 14, 20)!;
	if (!expect(location_matches(response, GOOD_URI, 7, 12, 13),
			"second formal definition from call argument")) return 1;
	response = position_call(child, "textDocument/definition", 179, GOOD_URI, 15, 6)!;
	if (!expect(location_matches(response, GOOD_URI, 14, 5, 11),
			"call result definition")) return 1;
	response = position_call(child, "textDocument/hover", 180, GOOD_URI, 8, 13)!;
	if (!expect(hover_markdown(response).contains("procedure parameter"),
			"procedure parameter hover")) return 1;
	response = position_call(child, "textDocument/definition", 181, GOOD_URI, 7, 15)!;
	if (!expect(location_matches(response, GOOD_URI, 2, 4, 11),
			"global ro mediator definition")) return 1;
	response = position_call(child, "textDocument/definition", 182, GOOD_URI, 7, 27)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 4, 12),
			"global rw mediator definition")) return 1;
	return 0;
}

const String MED_FORMAL_TEXT = "layout Entry: value:i64, other:i64\n"
	"res shared, field, Entry[4]\n"
	"med shared_m, shared, field\n"
	"proc first(value, med input_m:rw:Entry):\n"
	"    load vv0, [input_m + 0].value\n"
	"    ret\n"
	"proc second(value, med input_m:rw:Entry, med renamed_m:rw:Entry):\n"
	"    load vv1, [input_m + 0].other\n"
	"    call first(value, input_m)\n"
	"    ret\n"
	"mov number, 1\n"
	"call second(number, shared_m, shared_m)\n"
	"ret\n";

fn int? navigation_mediator_formal_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(MED_FORMAL_TEXT, 80))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "mediator formal document")) return 1;
	response = position_call(child, "textDocument/definition", 183, GOOD_URI, 3, 24)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 22, 29),
			"formal declaration definition")) return 1;
	response = position_call(child, "textDocument/definition", 184, GOOD_URI, 4, 17)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 22, 29),
			"formal body definition")) return 1;
	response = position_call(child, "textDocument/definition", 185, GOOD_URI, 7, 17)!;
	if (!expect(location_matches(response, GOOD_URI, 6, 23, 30),
			"same formal name in another procedure")) return 1;
	response = position_call(child, "textDocument/definition", 186, GOOD_URI, 8, 24)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 22, 29),
			"callee formal definition from call actual")) return 1;
	response = position_call(child, "textDocument/definition", 187, GOOD_URI, 4, 30)!;
	if (!expect(location_matches(response, GOOD_URI, 0, 14, 19),
			"symbolic typed field definition")) return 1;
	response = position_call(child, "textDocument/hover", 188, GOOD_URI, 7, 30)!;
	if (!expect(hover_markdown(response).contains("i64 field of `Entry`; offset 8 bytes."),
			"symbolic typed field hover")) return 1;
	response = position_call(child, "textDocument/hover", 189, GOOD_URI, 4, 17)!;
	String markdown = hover_markdown(response);
	if (!expect(markdown.contains("input_m") && markdown.contains("Entry") &&
			markdown.contains("procedure parameter"), "formal hover")) return 1;
	response = position_call(child, "textDocument/definition", 190, GOOD_URI, 2, 6)!;
	if (!expect(location_matches(response, GOOD_URI, 2, 4, 12),
			"global mediator remains independent")) return 1;
	response = lsp_call_json(child, open_message(BAD_URI, PROC_VALUE_TEXT, 81))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "formal switch document")) return 1;
	response = position_call(child, "textDocument/definition", 191, GOOD_URI, 4, 17)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 22, 29),
			"formal document model restored")) return 1;
	return 0;
}

fn int? navigation_checks(Process* child) {
	if (navigation_hover_definition_checks(child)! != 0) return 1;
	if (navigation_document_switch_checks(child)! != 0) return 1;
	if (navigation_field_type_checks(child)! != 0) return 1;
	if (navigation_regression_checks(child)! != 0) return 1;
	if (navigation_hover_metadata_checks(child)! != 0) return 1;
	if (navigation_view_checks(child)! != 0) return 1;
	if (navigation_value_checks(child)! != 0) return 1;
	if (navigation_procedure_value_checks(child)! != 0) return 1;
	if (navigation_mediator_formal_checks(child)! != 0) return 1;
	return 0;
}

const String NAMESPACE_TEXT = "layout Entry: value:i64\n"
	"res entries, field, Entry[2]\n"
	"med worker_m, entries, field\n"
	"proc worker_m:\n"
	"    ret\n"
	"probe worker_m\n"
	"call worker_m\n"
	"ret\n";

const String KEYWORD_TEXT = "layout Entry: layout:i64\n"
	"res res, field, Entry[2]\n"
	"med res_m, res, field\n"
	"load vv0, [res_m + 0].layout\n"
	"print vv0\n"
	"ret\n";

const String SYNC_OUT_TEXT = "cav m, field\n"
	"res x, m, 8\n"
	"med x_m, x, m\n"
	"med before_m, ou\n"
	"casc c: x_m -> out[m]\n"
	"endc\n"
	"med after_m, ou\n"
	"decay m\n"
	"ret\n";

const String ASYNC_OUT_TEXT = "cav m, field\n"
	"res x, m, 8\n"
	"med x_m, x, m\n"
	"acasc c: x_m -> out\n"
	"endc\n"
	"await completed\n"
	"decay m\n"
	"ret\n";

fn int? navigation_namespace_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(NAMESPACE_TEXT, 3))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "namespace document")) return 1;
	response = position_call(child, "textDocument/definition", 140, GOOD_URI, 5, 8)!;
	if (!expect(location_matches(response, GOOD_URI, 2, 4, 12), "mediator wins in probe")) return 1;
	response = position_call(child, "textDocument/definition", 141, GOOD_URI, 6, 6)!;
	if (!expect(location_matches(response, GOOD_URI, 3, 5, 13), "procedure wins in call")) return 1;
	response = lsp_call_json(child, change_message(KEYWORD_TEXT, 4))!;
	(void)response;
	response = position_call(child, "textDocument/definition", 142, GOOD_URI, 3, 24)!;
	if (!expect(
		location_matches(response, GOOD_URI, 0, 14, 20),
		"keyword field declaration"
	)) return 1;
	response = position_call(child, "textDocument/definition", 143, GOOD_URI, 2, 13)!;
	if (!expect(
		location_matches(response, GOOD_URI, 1, 4, 7),
		"keyword cell declaration"
	)) return 1;
	return 0;
}

fn int? navigation_cascade_out_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(SYNC_OUT_TEXT, 4))!;
	(void)response;
	response = position_call(child, "textDocument/definition", 144, GOOD_URI, 4, 16)!;
	if (!expect(
		location_matches(response, GOOD_URI, 4, 15, 18),
		"synchronous cascade output"
	)) return 1;
	response = position_call(child, "textDocument/completion", 145, GOOD_URI, 3, 16)!;
	if (!expect(
		completion_matches(response, { }, false),
		"cascade output before declaration"
	)) return 1;
	response = position_call(child, "textDocument/completion", 146, GOOD_URI, 6, 15)!;
	if (!expect(
		completion_matches(response, { "out" }, false),
		"cascade output after declaration"
	)) return 1;
	response = lsp_call_json(child, change_message(ASYNC_OUT_TEXT, 5))!;
	(void)response;
	response = position_call(child, "textDocument/definition", 147, GOOD_URI, 3, 17)!;
	if (!expect(
		location_matches(response, GOOD_URI, 3, 16, 19),
		"asynchronous cascade output"
	)) return 1;
	return 0;
}

const String CONTRACT_NAV_TEXT = "res input, field, 8\n"
	"med input_m, input, field\n"
	"proc convert(input_m: ro):\n"
	"    load vv0, [input_m + 0]\n    ret\nret\n";

fn int? navigation_contract_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(CONTRACT_NAV_TEXT, 6))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "contract document")) return 1;
	response = position_call(child, "textDocument/definition", 148, GOOD_URI, 2, 15)!;
	if (!expect(location_matches(response, GOOD_URI, 1, 4, 11),
			"contract mediator definition")) return 1;
	return 0;
}

fn int? navigation_regression_checks(Process* child) {
	if (navigation_namespace_checks(child)! != 0) return 1;
	if (navigation_cascade_out_checks(child)! != 0) return 1;
	if (navigation_contract_checks(child)! != 0) return 1;
	return 0;
}

const String FIELD_HOVER_TEXT = "layout Pair: tag:u8, value:i64, signed:i8, "
	"half:u16, signed_half:i16, word:i32, tail:u32, wide:i64, bits:u64, "
	"single:f32, double:f64\n"
	"res pair, field, Pair\n"
	"med pair_m, pair, field\n"
	"loadb vv0, [pair_m + 0].tag\n"
	"load vv1, [pair_m + 0].value\n"
	"load.i8 vv2, [pair_m + 0].signed\n"
	"load.u16 vv3, [pair_m + 0].half\n"
	"load.i16 vv4, [pair_m + 0].signed_half\n"
	"load.i32 vv5, [pair_m + 0].word\n"
	"load.u32 vv6, [pair_m + 0].tail\n"
	"load.i64 vv7, [pair_m + 0].wide\n"
	"load.u64 vv8, [pair_m + 0].bits\n"
	"load.f32 vv9, [pair_m + 0].single\n"
	"load.f64 vva, [pair_m + 0].double\n"
	"ret\n";

const String PARTIAL_FIELD_HOVER_TEXT = "layout Pair: tag:u8, value:i64, signed:i8, "
	"half:u16, signed_half:i16\n"
	"res pair, field, Pair\n"
	"med pair_m, pair, field\n"
	"loadb vv0, [pair_m + 0].tag\n"
	"load vv1, [pair_m + 0].value\n"
	"load.i8 vv2, [pair_m + 0].signed\n"
	"load.u16 vv3, [pair_m + 0].half\n"
	"load.i16 vv4, [pair_m + 0].signed_half\n"
	"load vv5, [pair_m + 0].\n"
	"ret\n";

fn int? navigation_field_hover(Process* child, int id, int line, int character,
		String field, String type, int offset) {
	Object* response = position_call(child, "textDocument/hover", id, GOOD_URI,
		line, character)!;
	DString expected = dstring::temp();
	expected.appendf("%s\n```\n%s field of `Pair`; offset %d bytes.",
		field, type, offset);
	if (!hover_markdown(response).contains(expected.str_view())) {
		io::eprintfn("field hover id=%d expected=%s actual=%s", id,
			expected.str_view(), hover_markdown(response));
		return 1;
	}
	return 0;
}

fn int? navigation_field_type_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(FIELD_HOVER_TEXT, 20))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "valid field hover document")) return 1;
	if (navigation_field_hover(child, 160, 3, 25, "tag", "u8", 0)! != 0) return 1;
	if (navigation_field_hover(child, 161, 4, 25, "value", "i64", 8)! != 0) return 1;
	if (navigation_field_hover(child, 164, 5, 30, "signed", "i8", 16)! != 0) return 1;
	if (navigation_field_hover(child, 166, 6, 30, "half", "u16", 18)! != 0) return 1;
	if (navigation_field_hover(child, 167, 7, 32, "signed_half", "i16", 20)! != 0) return 1;
	if (navigation_field_hover(child, 170, 8, 30, "word", "i32", 24)! != 0) return 1;
	if (navigation_field_hover(child, 171, 9, 30, "tail", "u32", 28)! != 0) return 1;
	if (navigation_field_hover(child, 172, 10, 30, "wide", "i64", 32)! != 0) return 1;
	if (navigation_field_hover(child, 173, 11, 30, "bits", "u64", 40)! != 0) return 1;
	if (navigation_field_hover(child, 174, 12, 30, "single", "f32", 48)! != 0) return 1;
	if (navigation_field_hover(child, 175, 13, 30, "double", "f64", 56)! != 0) return 1;
	response = lsp_call_json(child, change_message(PARTIAL_FIELD_HOVER_TEXT, 21))!;
	if (!expect(json_diagnostics(response)!.len() > 0, "partial field hover document")) return 1;
	if (navigation_field_hover(child, 162, 3, 25, "tag", "u8", 0)! != 0) return 1;
	if (navigation_field_hover(child, 163, 4, 25, "value", "i64", 8)! != 0) return 1;
	if (navigation_field_hover(child, 165, 5, 30, "signed", "i8", 16)! != 0) return 1;
	if (navigation_field_hover(child, 168, 6, 30, "half", "u16", 18)! != 0) return 1;
	if (navigation_field_hover(child, 169, 7, 32, "signed_half", "i16", 20)! != 0) return 1;
	String[] paths = {
		"tests/fixtures/numeric8/numeric8_wrap.rza",
		"tests/fixtures/numeric16/numeric16_wrap.rza",
		"tests/fixtures/numeric16/numeric16_div_shift.rza",
		"tests/fixtures/numeric16/numeric16_async.rza",
		"tests/fixtures/numeric32/numeric32_wrap.rza",
		"tests/fixtures/numeric32/numeric32_div_shift.rza",
		"tests/fixtures/numeric32/numeric32_async.rza",
		"tests/fixtures/numeric64/numeric64_wrap.rza",
		"tests/fixtures/numeric64/numeric64_div_shift.rza",
		"tests/fixtures/numeric64/numeric64_async.rza",
		"tests/fixtures/core/float_arith.rza",
		"tests/fixtures/core/float_compare.rza",
		"tests/fixtures/core/float_special.rza",
		"tests/fixtures/core/float_nontrapping.rza",
		"tests/fixtures/core/float_cvt.rza",
		"tests/fixtures/core/float_bitcast.rza",
		"tests/fixtures/core/float_cvt_boundaries.rza",
	};
	int version = 22;
	foreach (path : paths) {
		char[] numeric = read_file(path, navigation_source_buf[..])!;
		response = lsp_call_json(child, change_message((String)numeric, version))!;
		version++;
		if (!expect(json_diagnostics(response)!.len() == 0,
				"active numeric LSP document")) return 1;
	}
	String[] invalid = {
		"shr.u8", "shr.u16", "slt.u16", "ult.i16", "shr.u32", "slt.u32",
		"shr.u64", "slt.u64", "ult.i64", "ult.i32", "cvt.i64", "bitcast.u64",
		"mod.f32", "mod.f64",
	};
	foreach (token : invalid) {
		String source = string::tformat("%s output, input, 1\nret\n", token);
		response = lsp_call_json(child, change_message(source, version))!;
		version++;
		Object* diagnostic = json_diagnostics(response)!.get_at(0);
		String message = string::tformat("unknown op %s", token);
		if (!expect((diagnostic.get_string("message") ?? "").contains(message),
				"invalid numeric operation diagnostic")) return 1;
	}
	return 0;
}
