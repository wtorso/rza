module rza_tests;

import std::collections::object;
import std::core::dstring;
import std::os::process;
import std::io;

const sz TEST_LSP_RESPONSE_MAX = 4194304;

const String COMPLETION_TEXT = "layout Ring: read_pos:i64, count:i64, "
	+++ "input:i64, output:i64, status:i64\n"
	"layout Slot: value:i64\n"
	"res ring, field, Ring\n"
	"res slots, field, Slot[4]\n"
	"med ring_m, ring, field\n"
	"med slots_m, slots, field\n"
	"proc push:\n"
	"    call p\n"
	"    ret\n"
	"proc pop:\n"
	"    ret\n"
	"call pu\n"
	"res other, f\n"
	"res values, field, R\n"
	"med other_m, sl\n"
	"med second_m, slots, f\n"
	"probe ring\n"
	"store [ring_m + 0].c, stored\n"
	"load loaded, [ring\n"
	"decay f\n"
	"call p\n"
	"store [ring\n"
	"storeb [ring\n"
	"store stored, ring\n"
	"loadb byte, [ring\n"
	"load.u32 word, [ring\n"
	"store.i64 [ring\n"
	"load.f32 single, [ring\n"
	"store.f64 [ring\n"
	"ret\n";

const String COMPLETION_TYPE_TEXT = "layout Pair: tag:u8, value:i64, signed:i8, "
	"half:u16, signed_half:i16, word:i32, tail:u32, wide:i64, bits:u64, "
	"single:f32, double:f64\n"
	"res pair, field, Pair\n"
	"med pair_m, pair, field\n"
	"load vv0, [pair_m + 0].\n"
	"load.i8 vv1, [pair\n"
	"load.u32 vv2, [pair\n"
	"store.i8 [pair\n"
	"store.i64 [pair\n"
	"load.u16 vv3, [pair\n"
	"store.u16 [pair\n"
	"load.i64 vv4, [pair\n"
	"load.f32 vv5, [pair\n"
	"store.f64 [pair\n"
	"ret\n";

fn bool completion_matches(Object* response, String[] expected, bool incomplete) {
	Object* result = response.get("result") ?? null;
	if (result == null || result.is_null()) return false;
	Object* items   = result.get("items") ?? null;
	Object* partial = result.get("isIncomplete") ?? null;
	if (items == null || partial == null || !items.is_indexable()) return false;
	if (!partial.is_bool() || partial.b != incomplete) return false;
	if (items.get_len() != expected.len) return false;
	foreach (want : expected) {
		bool found = false;
		for (sz i = 0; i < items.get_len(); i++) {
			Object* item = items.get_at(i);
			if ((item.get_string("label") ?? "") == want) {
				found = true;
				break;
			}
		}
		if (!found) return false;
	}
	return true;
}

fn int? expect_completion(
	Process* child,
	int id,
	int line,
	int character,
	String[] expected,
	bool incomplete
) {
	Object* response = position_call(
		child,
		"textDocument/completion",
		id,
		GOOD_URI,
		line,
		character
	)!;
	if (!expect(completion_matches(response, expected, incomplete), "completion mismatch")) {
		io::eprintfn("completion id=%d response=%s", id, response);
		return 1;
	}
	return 0;
}

fn int? completion_name_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(COMPLETION_TEXT, 2))!;
	(void)response;
	if (expect_completion(child, 110, 11, 7, { "push" }, false)! != 0) return 1;
	if (expect_completion(child, 111, 12, 12, { "field" }, false)! != 0) return 1;
	if (expect_completion(child, 112, 13, 20, { "Ring" }, false)! != 0) return 1;
	if (expect_completion(child, 113, 14, 15, { "slots" }, false)! != 0) return 1;
	if (expect_completion(child, 114, 15, 22, { "field" }, false)! != 0) return 1;
	if (expect_completion(child, 115, 16, 10, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 116, 17, 20, { "count" }, false)! != 0) return 1;
	if (expect_completion(child, 117, 18, 15, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 118, 19, 7, { }, false)! != 0) return 1;
	if (expect_completion(child, 119, 20, 6, { "push", "pop" }, false)! != 0) return 1;
	return 0;
}

fn int? completion_scope_checks(Process* child) {
	if (expect_completion(child, 120, 0, 0, { }, false)! != 0) return 1;
	if (expect_completion(child, 121, 7, 9, { }, false)! != 0) return 1;
	Object* response = position_call(child, "textDocument/completion", 122, GOOD_URI, 999, 0)!;
	if (!expect(completion_matches(response, { }, false), "completion outside document")) return 1;
	return 0;
}

fn int? completion_limit_checks(Process* child) {
	DString text = dstring::temp();
	for (int i = 0; i < 300; i++) text.appendf("proc p%d:\nret\n", i);
	text.append_string("call p\nret\n");
	Object* response = lsp_call_json(child, change_message(text.str_view(), 3))!;
	(void)response;
	String request = position_request("textDocument/completion", 130, GOOD_URI, 600, 6);
	String raw     = lsp_call(child, request)!;
	if (!expect(raw.len <= TEST_LSP_RESPONSE_MAX, "completion response budget")) return 1;
	Object* message = json_message(raw)!;
	Object* result  = message.get("result")!;
	Object* items   = result.get("items")!;
	Object* partial = result.get("isIncomplete")!;
	if (!expect(
		items.get_len() == 256 && partial.is_bool() && partial.b,
		"completion cap and incomplete flag"
	)) return 1;
	return 0;
}

fn int? completion_view_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(VIEW_REF_TEXT, 40))!;
	(void)response;
	DString text = dstring::temp("res raw, field, 16\nmed raw_m, raw, field\n"
		"view raw_v_m, raw_m, 0, 8\nview nested_m, ra\nret\n");
	response = lsp_call_json(child, change_message(text.str_view(), 41))!;
	(void)response;
	return expect_completion(child, 130, 3, 17, { "raw_m", "raw_v_m" }, false);
}

const String VIEW_VALUE_COMPLETION_TEXT = "comptime a_const:i64 = 4\n"
	"res raw, field, 16\n"
	"med raw_m, raw, field\n"
	"mov alpha, 1\n"
	"proc scoped:\n"
	"    mov after_scope, 3\n"
	"    ret\n"
	"view slice_m, raw_m, a, a\n"
	"mov after, 5\n"
	"view other_m, raw_m, a, a\n"
	"ret\n";

fn int? completion_view_value_checks(Process* child) {
	int status = 0;
	Object* response = lsp_call_json(child, change_message(VIEW_VALUE_COMPLETION_TEXT, 64))!;
	(void)response;
	if (expect_completion(child, 187, 7, 18, { "raw_m" }, false)! != 0) status = 1;
	if (expect_completion(child, 188, 7, 22, { "a_const", "alpha" }, false)! != 0) status = 1;
	if (expect_completion(child, 189, 7, 25, { "a_const", "alpha" }, false)! != 0) status = 1;
	if (expect_completion(child, 190, 9, 22, { "a_const", "after", "alpha" }, false)! != 0) {
		status = 1;
	}
	if (expect_completion(child, 191, 9, 25, { "a_const", "after", "alpha" }, false)! != 0) {
		status = 1;
	}
	return status;
}

fn int? completion_float_conversion_checks(Process* child) {
	DString text = dstring::temp("res raw, field, 16\nmed raw_m, raw, field\n"
		"mov.f64 vv0, 0x3ff0000000000000\ncvt.f32.f64 vv1, vv0\n"
		"bitcast.u32.f32 vv2, vv1\nload.f32 vv3, [raw\nret\n");
	Object* response = lsp_call_json(child, change_message(text.str_view(), 60))!;
	if (!expect(json_diagnostics(response)!.len() > 0,
			"incomplete float conversion mediator")) return 1;
	return expect_completion(child, 150, 5, 18, { "raw_m" }, false);
}

const String VALUE_COMPLETION_TEXT = "comptime LIMIT:i64 = 4\n"
	"mov alpha, 1\n"
	"print a\n"
	"mov after, 2\n"
	"mov constant, L\n"
	"proc scoped:\n"
	"    mov inside, 3\n"
	"    print i\n"
	"    ret\n"
	"print i\n"
	"ret\n";

const String PARAM_COMPLETION_TEXT = "mov initial, 1\n"
	"jmp loop(initial)\n"
	"loop(current):\n"
	"print c\n"
	"ret\n";

fn int? completion_value_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(VALUE_COMPLETION_TEXT, 60))!;
	(void)response;
	if (expect_completion(child, 170, 2, 7, { "alpha" }, false)! != 0) return 1;
	if (expect_completion(child, 171, 4, 15, { "LIMIT" }, false)! != 0) return 1;
	if (expect_completion(child, 172, 7, 11, { "inside" }, false)! != 0) return 1;
	if (expect_completion(child, 173, 9, 7, { }, false)! != 0) return 1;
	response = lsp_call_json(child, change_message(PARAM_COMPLETION_TEXT, 61))!;
	(void)response;
	return expect_completion(child, 174, 3, 7, { "current" }, false);
}

const String KIND_COMPLETION_TEXT = "comptime a_const:i64 = 4\n"
	"comptime f_const:i64 = 2\n"
	"mov alpha, 1\n"
	"mov folded, 3\n"
	"print a\n"
	"mov after, 5\n"
	"comptime next:i64 = a\n"
	"mov result, f\n"
	"cvt.f64.i64 converted, a\n"
	"brz a, done\n"
	"done:\n"
	"ret\n";

const String PARAM_KIND_COMPLETION_TEXT = "comptime c_const:i64 = 1\n"
	"mov current, 1\n"
	"jmp loop(c)\n"
	"loop(beta):\n"
	"print b\n"
	"ret\n";

fn int? completion_value_kind_checks(Process* child) {
	int status = 0;
	Object* response = lsp_call_json(child, change_message(KIND_COMPLETION_TEXT, 62))!;
	(void)response;
	if (expect_completion(child, 180, 4, 7, { "alpha" }, false)! != 0) status = 1;
	if (expect_completion(child, 181, 6, 21, { "a_const" }, false)! != 0) status = 1;
	if (expect_completion(child, 182, 7, 13, { "f_const", "folded" }, false)! != 0) {
		status = 1;
	}
	if (expect_completion(child, 183, 8, 24, { "alpha", "after" }, false)! != 0) status = 1;
	if (expect_completion(child, 184, 9, 5, { "alpha", "after" }, false)! != 0) status = 1;
	response = lsp_call_json(child, change_message(PARAM_KIND_COMPLETION_TEXT, 63))!;
	(void)response;
	if (expect_completion(child, 185, 2, 10, { "current" }, false)! != 0) status = 1;
	if (expect_completion(child, 186, 4, 7, { "beta" }, false)! != 0) status = 1;
	return status;
}

fn int? completion_procedure_value_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(PROC_VALUE_TEXT, 65))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "procedure completion document")) {
		return 1;
	}
	response = position_call(child, "textDocument/completion", 192, GOOD_URI, 8, 14)!;
	if (!expect(completion_matches(response, { "a" }, false),
			"procedure parameter completion label")) return 1;
	if (!expect(completion_detail_matches(response, "a", "procedure parameter"),
			"procedure parameter completion detail")) return 1;
	return 0;
}

fn int? completion_mediator_formal_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(MED_FORMAL_TEXT, 80))!;
	if (!expect(json_diagnostics(response)!.len() == 0, "formal completion document")) return 1;
	if (expect_completion(child, 193, 4, 28, { "value", "other" }, false)! != 0) return 1;
	if (expect_completion(child, 194, 8, 22,
			{ "shared_m", "renamed_m", "input_m" }, false)! != 0) return 1;
	if (expect_completion(child, 195, 8, 18, { "value" }, false)! != 0) return 1;
	return expect_completion(child, 196, 11, 20, { "shared_m" }, false);
}

fn int? completion_checks(Process* child) {
	if (completion_name_checks(child)! != 0) return 1;
	if (completion_scope_checks(child)! != 0) return 1;
	if (completion_limit_checks(child)! != 0) return 1;
	if (completion_regression_checks(child)! != 0) return 1;
	if (completion_type_detail_checks(child)! != 0) return 1;
	if (completion_view_checks(child)! != 0) return 1;
	if (completion_view_value_checks(child)! != 0) return 1;
	if (completion_float_conversion_checks(child)! != 0) return 1;
	if (completion_value_checks(child)! != 0) return 1;
	if (completion_value_kind_checks(child)! != 0) return 1;
	if (completion_procedure_value_checks(child)! != 0) return 1;
	if (completion_mediator_formal_checks(child)! != 0) return 1;
	return 0;
}

fn int? navigation_churn_requests(Process* child, int iteration) {
	Object* response = position_call(
		child,
		"textDocument/hover",
		10000 + iteration,
		GOOD_URI,
		1,
		8
	)!;
	(void)response;
	response = position_call(child, "textDocument/completion", 20000 + iteration, GOOD_URI, 1, 8)!;
	(void)response;
	return 0;
}

const String FIELD_SCOPE_TEXT = "layout Entry: value:i64\n"
	"proc first:\n"
	"    cav local, first\n"
	"    res entries, local, Entry\n"
	"    med entries_m, entries, local\n"
	"    ret\n"
	"proc second:\n"
	"    load vv0, [entries_m + 0].v\n"
	"    ret\n"
	"call first\n";

const String FORWARD_FIELD_TEXT = "layout Entry: value:i64\n"
	"res entries, field, Entry[2]\n"
	"load vv0, [entries_m + 0].v\n"
	"med entries_m, entries, field\n"
	"ret\n";

fn int? completion_store_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(COMPLETION_TEXT, 4))!;
	(void)response;
	if (expect_completion(child, 123, 21, 11, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 124, 22, 12, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 125, 23, 15, { }, false)! != 0) return 1;
	return 0;
}

fn int? completion_numeric_context_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(COMPLETION_TEXT, 5))!;
	(void)response;
	if (expect_completion(child, 128, 24, 16, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 129, 25, 19, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 131, 26, 15, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 140, 27, 19, { "ring_m" }, false)! != 0) return 1;
	if (expect_completion(child, 141, 28, 15, { "ring_m" }, false)! != 0) return 1;
	return 0;
}

fn int? completion_field_scope_checks(Process* child) {
	Object* response = lsp_call_json(child, change_message(FIELD_SCOPE_TEXT, 3))!;
	(void)response;
	if (expect_completion(child, 126, 6, 31, { }, false)! != 0) return 1;
	response = lsp_call_json(child, change_message(FORWARD_FIELD_TEXT, 4))!;
	(void)response;
	if (expect_completion(child, 127, 2, 31, { }, false)! != 0) return 1;
	return 0;
}

fn int? completion_regression_checks(Process* child) {
	if (completion_store_checks(child)! != 0) return 1;
	if (completion_numeric_context_checks(child)! != 0) return 1;
	if (completion_field_scope_checks(child)! != 0) return 1;
	return 0;
}

fn bool completion_detail_matches(Object* response, String label, String detail) {
	Object* result = response.get("result") ?? null;
	if (result == null) return false;
	Object* items = result.get("items") ?? null;
	if (items == null || !items.is_indexable()) return false;
	for (sz i = 0; i < items.get_len(); i++) {
		Object* item = items.get_at(i);
		if ((item.get_string("label") ?? "") != label) continue;
		return (item.get_string("detail") ?? "") == detail;
	}
	return false;
}

fn int? completion_type_detail_checks(Process* child) {
	Object* diagnostics = lsp_call_json(child, change_message(COMPLETION_TYPE_TEXT, 6))!;
	if (!expect(json_diagnostics(diagnostics)!.len() > 0,
			"field completion document is intentionally invalid")) return 1;
	Object* response = position_call(child, "textDocument/completion", 132, GOOD_URI, 3, 23)!;
	if (!expect(completion_matches(response,
			{ "tag", "value", "signed", "half", "signed_half", "word", "tail", "wide", "bits",
				"single", "double" },
			false), "field completion labels")) return 1;
	if (!expect(completion_detail_matches(response, "tag", "u8 field"),
			"u8 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "value", "i64 field"),
			"i64 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "signed", "i8 field"),
			"i8 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "half", "u16 field"),
			"u16 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "signed_half", "i16 field"),
			"i16 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "word", "i32 field"),
			"i32 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "tail", "u32 field"),
			"u32 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "wide", "i64 field"),
			"i64 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "bits", "u64 field"),
			"u64 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "single", "f32 field"),
			"f32 completion detail")) return 1;
	if (!expect(completion_detail_matches(response, "double", "f64 field"),
			"f64 completion detail")) return 1;
	if (expect_completion(child, 133, 4, 18, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 134, 5, 18, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 135, 6, 14, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 136, 7, 15, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 137, 8, 19, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 138, 9, 15, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 139, 10, 18, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 142, 11, 19, { "pair_m" }, false)! != 0) return 1;
	if (expect_completion(child, 143, 12, 15, { "pair_m" }, false)! != 0) return 1;
	return 0;
}
