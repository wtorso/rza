module rez3asm;

import std::core::dstring;

fn void formal_grammar_preserves_legacy_header_distinctions() @test {
	prepare_checker("layout Entry: value:i64\nres raw, field, 8\n"
		"med global_m, raw, field\n"
		"proc mixed(first, med raw_m:ro, second, med entries_m:rw:Entry)(global_m:ro):\n"
		"ret\nproc legacy(global_m:rw):\nret\nproc plain:\nret\nproc empty():\nret\nret\n");
	assert(procs.len() == 4 && proc_params.len() == 4 && meds.len() == 3);
	assert(procs[0].param_count == 4 && procs[0].contracted);
	assert(procs[0].med_count == 1 && procs[1].med_count == 1);
	assert(procs[1].param_count == 0 && procs[1].contracted);
	assert(!procs[2].contracted && procs[3].contracted);
	assert(proc_params[0].kind == ProcParamKind.VALUE);
	assert(proc_params[1].kind == ProcParamKind.MEDIATOR);
	assert(proc_params[1].value == -1 && proc_params[1].med == 1);
	assert(proc_params[1].layout == -1 && proc_params[1].read_only);
	assert(proc_params[2].kind == ProcParamKind.VALUE);
	assert(proc_params[3].kind == ProcParamKind.MEDIATOR);
	assert(proc_params[3].value == -1 && proc_params[3].med == 2);
	assert(proc_params[3].layout == 0 && !proc_params[3].read_only);
	assert(med_layout(0) == -1 && med_layout(1) == -1 && med_layout(2) == 0);
	assert(med_home(0) == 0 && med_home(1) == -1 && med_home(2) == -1);
	assert(med_formal_param(0) == -1 && med_formal_param(1) == 1);
	assert(med_formal_param(2) == 3 && med_formal_param(-1) == -1);
	assert(proc_mediator_param(1, 1) == 1 && proc_mediator_param(2, 1) == 3);
	assert(proc_mediator_param(1, 2) == -1 && proc_mediator_param(-1, 1) == -1);
	assert(find_med("raw_m", 1) == 1 && find_med("raw_m", 0) == -1);
	assert(find_med("raw_m", 2) == -1 && find_med("global_m", 1) == 0);
	assert(med_map.count == 1 && @ok(med_map.get("global_m")));
	assert(!med_map.has_key("raw_m") && !med_map.has_key("entries_m"));
	assert(program_has_mediator_formals());
	free_checker();
	prepare_checker("proc id(value):\nret value\nret\n");
	assert(!program_has_mediator_formals());
	free_checker();
}

fn void check_combined_formal_budget(int count) {
	DString source = dstring::temp("proc packed(");
	defer source.free();
	for (int i = 0; i < count; i++) {
		if (i > 0) source.append_string(", ");
		if (i % 3 == 0) {
			source.appendf("value%d", i);
		} else {
			source.appendf("med formal%d_m:ro", i);
		}
	}
	source.append_string("):\nret\nret\n");
	if (count == PROC_PARAM_MAX) {
		prepare_checker(source.str_view());
		assert(procs[0].param_count == PROC_PARAM_MAX);
		assert(proc_params.len() == PROC_PARAM_MAX && meds.len() > 0);
	} else {
		start_invalid_layout(source.str_view());
		assert(violations == 1 && lsp_diags.len() == 1);
		assert(lsp_diags[0].line == 1 && lsp_diags[0].rule == "STRUCT");
		assert(lsp_diags[0].msg == "procedure parameter capacity exceeded");
		assert(procs[0].param_count == PROC_PARAM_MAX);
	}
	free_checker();
}

fn void formal_parameter_budget_is_combined_and_ordered() @test {
	assert(PROC_PARAM_MAX == 64);
	check_combined_formal_budget(64);
	check_combined_formal_budget(65);
}

fn void formal_names_have_procedure_identity() @test {
	prepare_checker("proc first(med input_m:ro):\nret\n"
		"proc second(value, med input_m:rw):\nret\nret\n");
	assert(meds.len() == 2 && proc_params.len() == 3 && med_map.count == 0);
	assert(proc_params[0].name == proc_params[2].name);
	assert(meds[0].name == meds[1].name && meds[0].cname != meds[1].cname);
	assert(meds[0].cname == "m_Pfirst_0" && meds[1].cname == "m_Psecond_1");
	assert(meds[0].root == 0 && meds[1].root == 2);
	assert(find_med("input_m", 1) == 0 && find_med("input_m", 2) == 1);
	assert(proc_mediator_param(0, 1) == 0 && proc_mediator_param(1, 2) == 1);
	free_checker();
}

fn void formal_names_reject_global_formal_and_local_duplicates() @test {
	expect_layout_error("res raw, field, 8\nmed shared_m, raw, field\n"
		"proc p(med shared_m:ro):\nret\n", 3, "DUP", "duplicate name shared_m");
	expect_layout_error("proc p(med shared_m:ro):\nret\nres raw, field, 8\n"
		"med shared_m, raw, field\n", 4, "DUP", "duplicate name shared_m");
	expect_layout_error("proc p(med same_m:ro, med same_m:rw):\nret\n", 1,
		"DUP", "duplicate name same_m");
	expect_layout_error("proc p(med same_m:ro, same_m):\nret\n", 1,
		"DUP", "duplicate name same_m");
	expect_layout_error("res raw, field, 8\nmed global_m, raw, field\n"
		"proc p(med local_m:ro)(global_m:ro):\nview local_m, global_m, 0, 1\nret\n",
		4, "DUP", "duplicate name local_m");
	expect_layout_error("res raw, field, 8\nmed global_m, raw, field\n"
		"proc p(med global_m:ro)(global_m:ro):\nret\n", 3,
		"DUP", "duplicate name global_m");
}

fn void check_non_mediator_global_order(bool globals_first) {
	if (globals_first) {
		prepare_checker("res cell_m, field, 8\ncav frame_m, field\n"
			"proc p(med cell_m:ro, med frame_m:ro):\nret\nret\n");
	} else {
		prepare_checker("proc p(med cell_m:ro, med frame_m:ro):\nret\n"
			"res cell_m, field, 8\ncav frame_m, field\nret\n");
	}
	assert(cells.len() == 1 && find_cell("cell_m", 0) >= 0);
	assert(find_frame("frame_m", 0) >= 0);
	assert(meds.len() == 2 && proc_params.len() == 2 && med_map.count == 0);
	free_checker();
}

fn void formal_names_allow_non_mediator_globals_in_both_orders() @test {
	check_non_mediator_global_order(true);
	check_non_mediator_global_order(false);
}

fn void formal_memory_access_and_probe_use_symbolic_layout() @test {
	prepare_checker("layout Entry: key:i64, value:i64\n"
		"proc generic(med bytes_m:rw, med entries_m:rw:Entry):\n"
		"mov input, 42\nstore [bytes_m + 24], input\n"
		"load raw_copy, [bytes_m + 24]\nstore [entries_m + 12].key, input\n"
		"load typed_copy, [entries_m + 12].value\nprobe bytes_m\nprobe entries_m\n"
		"ret\nret\n");
	assert(meds.len() == 2 && cells.len() == 0 && instrs.len() == 9);
	assert(instrs[1].op == Op.STORE && instrs[1].x == 0 && instrs[1].y == -1);
	assert(instrs[2].op == Op.LOAD && instrs[2].x == 0 && instrs[2].b == 24);
	int key = find_layout_field(0, "key");
	int value = find_layout_field(0, "value");
	assert(instrs[3].op == Op.STORE && instrs[3].x == 1 && instrs[3].y == key);
	assert(instrs[4].op == Op.LOAD && instrs[4].x == 1 && instrs[4].y == value);
	assert(instrs[5].op == Op.PROBE && instrs[5].x == 0);
	assert(instrs[6].op == Op.PROBE && instrs[6].x == 1);
	free_checker();
}

fn void formal_read_only_access_has_capability_diagnostic() @test {
	expect_layout_error("proc p(med input_m:ro):\nmov value, 1\n"
		"store [input_m + 0], value\nret\nret\n", 3, "STRUCT",
		"proc p: store via read-only mediator input_m");
}

fn void formal_inventory_uses_symbolic_roots() @test {
	prepare_checker("layout Entry: value:i64\nres raw, field, 8\n"
		"res entries, field, Entry[2]\nmed raw_m, raw, field\n"
		"med entries_m, entries, field\nview entries_v_m, entries_m, 0, 1\n"
		"proc generic(med input_m:rw:Entry):\nret\nret\n");
	assert(meds.len() == 4 && cells.len() == 2 && med_map.count == 3);
	assert(meds[0].root_kind == MedRootKind.CELL && meds[0].root == 0);
	assert(meds[1].root_kind == MedRootKind.CELL && meds[1].root == 1);
	assert(meds[2].root_kind == MedRootKind.CELL && meds[2].root == 1);
	assert(meds[2].cell == meds[1].cell && meds[2].view_source == 1);
	assert(!med_is_formal(0) && !med_is_formal(2) && med_is_formal(3));
	assert(!med_is_formal(-1) && !med_is_formal((int)meds.len()));
	assert(meds[3].root_kind == MedRootKind.FORMAL && meds[3].root == 0);
	assert(meds[3].cell == -1 && meds[3].owner == -1 && meds[3].issuer == -1);
	assert(meds[3].gen == 0 && meds[3].home_gen == 0 && meds[3].extent == -1);
	assert(meds[3].scope == 1 && meds[3].view_source == -1);
	assert(med_layout(3) == 0 && med_home(3) == -1 && med_formal_param(3) == 0);
	assert(cells[0].med_count == 1 && cells[1].med_count == 2);
	assert(!med_map.has_key("input_m") && program_has_mediator_formals());
	free_checker();
}

fn void prepare_formal_verifier_case() {
	prepare_checker("layout Entry: value:i64\nres raw, field, 8\nmed raw_m, raw, field\n"
		"proc generic(value, med input_m:rw:Entry, med other_m:ro):\nret\nret\n");
}

fn void expect_formal_struct_error(String message) {
	verify_model();
	assert(violations == 1 && lsp_diags.len() == 1);
	assert(lsp_diags[0].rule == "STRUCT" && lsp_diags[0].msg == message);
	free_checker();
}

fn void verifier_rejects_fake_concrete_formal_metadata() @test {
	prepare_formal_verifier_case();
	meds[1].cell = 0;
	meds[1].owner = 0;
	meds[1].issuer = 0;
	meds[1].gen = frames[0].gen;
	meds[1].home_gen = frames[0].gen;
	meds[1].extent = cells[0].size;
	expect_formal_struct_error("mediator input_m has invalid symbolic metadata");
}

fn void verifier_rejects_invalid_symbolic_roots() @test {
	prepare_formal_verifier_case();
	meds[1].root = (int)proc_params.len();
	expect_formal_struct_error("mediator input_m has invalid symbolic root");
	prepare_formal_verifier_case();
	proc_params[1].med = 0;
	expect_formal_struct_error("mediator input_m has invalid symbolic root");
}

fn void verifier_rejects_duplicate_formal_scope_identity() @test {
	prepare_formal_verifier_case();
	meds[2].root = meds[1].root;
	expect_formal_struct_error("mediator other_m has invalid symbolic root");
	prepare_formal_verifier_case();
	proc_params[2].name = proc_params[1].name;
	meds[2].name = meds[1].name;
	expect_formal_struct_error("invalid procedure parameter scope");
}

fn void prepare_formal_view_verifier_case() {
	prepare_checker("layout Entry: value:i64\n"
		"proc generic(med input_m:rw:Entry, med other_m:rw:Entry, med raw_m:ro):\n"
		"view slice_m, input_m, 1, 2\nview nested_m, slice_m, 0, 1\nret\nret\n");
}

fn void verifier_accepts_symbolic_parent_with_constant_view() @test {
	prepare_formal_view_verifier_case();
	assert(meds.len() == 5 && meds[3].extent == 2 && meds[4].extent == 1);
	assert(med_layout(3) == 0 && med_formal_param(4) == 0);
	free_checker();
}

fn void verifier_rejects_cross_root_formal_view_with_same_nominal_layout() @test {
	prepare_formal_view_verifier_case();
	assert(med_layout(3) == med_layout(1));
	meds[3].root = meds[1].root;
	assert(meds[3].root != meds[0].root && med_layout(3) == 0);
	expect_formal_struct_error("view slice_m does not preserve source mediator metadata");
}

fn void verifier_rejects_formal_view_lifetime_and_capability_mismatch() @test {
	prepare_formal_view_verifier_case();
	meds[3].gen++;
	expect_formal_struct_error("view slice_m does not preserve source mediator metadata");
	prepare_formal_view_verifier_case();
	meds[3].read_only = true;
	expect_formal_struct_error("view slice_m does not preserve source mediator metadata");
}

fn void verifier_rejects_formal_view_known_extent_mismatch() @test {
	prepare_formal_view_verifier_case();
	meds[3].extent = 3;
	expect_formal_struct_error("view slice_m has invalid extent");
}

fn void verifier_rejects_negative_offset_with_symbolic_parent() @test {
	prepare_formal_view_verifier_case();
	meds[3].view_offset.immediate = immediate_from_i64(-1);
	assert(immediate_i64(meds[3].view_offset.immediate) == -1);
	assert(meds[0].extent == -1 && meds[3].extent == 2);
	expect_formal_struct_error("view slice_m has invalid offset");
}

fn void verifier_rejects_offset_beyond_known_formal_view_parent() @test {
	prepare_formal_view_verifier_case();
	meds[4].view_offset.immediate = immediate_from_i64(3);
	assert(meds[3].extent == 2 && meds[4].extent == 1);
	expect_formal_struct_error("view nested_m has invalid offset");
}

fn void check_formal_emission_rejected(bool library) {
	prepare_checker("proc p(med input_m:ro):\nret\nret\n");
	g_lib_mode = library;
	String code = emit();
	assert(code.len == 0 && violations == 1 && lsp_diags.len() == 1);
	assert(lsp_diags[0].rule == "STRUCT");
	assert(lsp_diags[0].msg == "C emission for mediator formals is not implemented");
	free_checker();
}

fn void c_emission_temporarily_rejects_mediator_formals() @test {
	check_formal_emission_rejected(false);
	check_formal_emission_rejected(true);
}


fn void mixed_calls_preserve_ordered_actuals_and_nominal_layouts() @test {
	prepare_checker("layout Entry: value:i64\nres raw, field, 8\n"
		"res short_entries, field, Entry[2]\nres long_entries, field, Entry[16]\n"
		"med raw_m, raw, field\nmed short_m, short_entries, field\n"
		"med long_m, long_entries, field\n"
		"proc consume(first, med bytes_m:ro, second, med entries_m:rw:Entry, "
		"med unused_m:ro:Entry):\nret\nmov x, 1\nmov y, 2\n"
		"call consume(x, raw_m, y, short_m, short_m)\n"
		"call consume(y, raw_m, x, long_m, short_m)\nret\n");
	assert(call_arg_count == 10 && procs[0].param_count == 5);
	int x = value_find("x", 0);
	int y = value_find("y", 0);
	assert(x >= 0 && y >= 0 && x != y);
	assert(call_args[0].kind == ProcParamKind.VALUE && call_args[0].value == x);
	assert(call_args[1].kind == ProcParamKind.MEDIATOR && call_args[1].med == 0);
	assert(call_args[2].value == y && call_args[3].med == 1 && call_args[4].med == 1);
	assert(call_args[5].value == y && call_args[6].med == 0 && call_args[7].value == x);
	assert(call_args[8].med == 2 && call_args[9].med == 1);
	for (int i = 0; i < call_arg_count; i++) {
		if (call_args[i].kind == ProcParamKind.VALUE) {
			assert(call_args[i].med == -1);
		} else {
			assert(call_args[i].value == -1 && call_args[i].med >= 0);
		}
	}
	free_checker();
}

fn void same_formal_forwarding_preserves_mediator_identity() @test {
	prepare_checker("layout Entry: value:i64\nres entries, field, Entry[2]\n"
		"med entries_m, entries, field\nproc leaf(value, med input_m:rw:Entry):\n"
		"ret\nproc middle(med input_m:rw:Entry, value):\n"
		"call leaf(value, input_m)\nret\nmov x, 1\ncall middle(entries_m, x)\nret\n");
	assert(call_arg_count == 4 && meds.len() == 3 && proc_params.len() == 4);
	assert(call_args[0].kind == ProcParamKind.VALUE);
	assert(call_args[0].value == proc_params[3].value);
	assert(call_args[1].kind == ProcParamKind.MEDIATOR && call_args[1].med == 2);
	assert(call_args[1].value == -1 && meds[2].scope == 2);
	assert(call_args[2].kind == ProcParamKind.MEDIATOR && call_args[2].med == 0);
	assert(call_args[3].kind == ProcParamKind.VALUE && call_args[3].med == -1);
	assert(med_actual_access(2, 2) == 1 && med_actual_access(2, 1) == -1);
	free_checker();
}

fn void direct_and_forwarded_capability_matrix_accepts_non_escalations() @test {
	prepare_checker("res raw, field, 8\nmed raw_m, raw, field\n"
		"proc leaf_ro(med input_m:ro):\nret\nproc leaf_rw(med input_m:rw):\nret\n"
		"proc ro_ro(med input_m:ro):\ncall leaf_ro(input_m)\nret\n"
		"proc rw_ro(med input_m:rw):\ncall leaf_ro(input_m)\nret\n"
		"proc rw_rw(med input_m:rw):\ncall leaf_rw(input_m)\nret\n"
		"call leaf_ro(raw_m)\ncall leaf_rw(raw_m)\ncall ro_ro(raw_m)\n"
		"call rw_ro(raw_m)\ncall rw_rw(raw_m)\nret\n");
	assert(med_actual_access(0, 0) == 1 && med_actual_access(-1, 0) == -1);
	assert(med_actual_access(3, 3) == 0 && med_actual_access(4, 4) == 1);
	assert(med_actual_access(5, 5) == 1 && med_actual_access(3, 4) == -1);
	assert(med_actual_access(3, (int)meds.len()) == -1);
	free_checker();
}

fn void mediator_calls_reject_capability_escalation() @test {
	expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
		"proc leaf(med input_m:rw):\nret\nproc middle(med input_m:ro):\n"
		"call leaf(input_m)\nret\ncall middle(raw_m)\nret\n", 6, "STRUCT",
		"proc middle: call requires rw access to input_m (callee leaf)");
	expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
		"proc leaf(med input_m:rw):\nret\nproc middle(raw_m:ro):\n"
		"call leaf(raw_m)\nret\nret\n", 6, "STRUCT",
		"proc middle: call requires rw access to raw_m (callee leaf)");
}

fn void mediator_calls_reject_nominal_layout_mismatches() @test {
	String prefix = "layout Entry: value:i64\nlayout Other: value:i64\n"
		"res raw, field, 8\nres entries, field, Entry[2]\nres others, field, Other[2]\n"
		"med raw_m, raw, field\nmed entries_m, entries, field\n"
		"med other_m, others, field\n";
	DString source = dstring::temp(prefix);
	source.append_string("proc consume(med input_m:ro:Entry):\nret\ncall consume(other_m)\nret\n");
	expect_layout_error(source.str_view(), 11, "STRUCT",
		"call consume: mediator layout mismatch for other_m");
	source = dstring::temp(prefix);
	source.append_string("proc consume(med input_m:ro:Entry):\nret\ncall consume(raw_m)\nret\n");
	expect_layout_error(source.str_view(), 11, "STRUCT",
		"call consume: mediator layout mismatch for raw_m");
	source = dstring::temp(prefix);
	source.append_string("proc consume(med input_m:ro):\nret\ncall consume(entries_m)\nret\n");
	expect_layout_error(source.str_view(), 11, "STRUCT",
		"call consume: mediator layout mismatch for entries_m");
}

fn void mediator_calls_reject_wrong_kinds_and_unknown_actuals() @test {
	expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\nproc id(value):\n"
		"ret value\ncall id(raw_m)\nret\n", 5, "STRUCT",
		"call id: mediator raw_m is not a value actual");
	expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
		"proc consume(med input_m:ro):\nret\nmov x, 1\ncall consume(x)\nret\n", 6,
		"STRUCT", "call consume: value x is not a mediator actual");
	expect_layout_error("proc consume(med input_m:ro):\nret\ncall consume(missing_m)\nret\n",
		3, "STRUCT", "call consume: unknown mediator missing_m");
	expect_layout_error("proc consume(med input_m:ro):\nret\ncall consume(1)\nret\n",
		3, "STRUCT", "bad name 1");
	expect_layout_error("proc id(value):\nret value\ncall id(missing)\nret\n",
		3, "STRUCT", "unknown value missing");
}

fn String mixed_call_boundary_program(int actual_count) {
	DString source = dstring::temp("res raw, field, 8\nmed raw_m, raw, field\nproc packed(");
	for (int i = 0; i < PROC_PARAM_MAX; i++) {
		if (i > 0) source.append_string(", ");
		if (i % 2 == 0) {
			source.appendf("value%d", i);
		} else {
			source.appendf("med formal%d_m:ro", i);
		}
	}
	source.append_string("):\nret\nmov value, 1\ncall packed(");
	for (int i = 0; i < actual_count; i++) {
		source.appendf("%s%s", i == 0 ? "" : ", ", i % 2 == 0 ? "value" : "raw_m");
	}
	source.append_string(")\nret\n");
	return source.str_view();
}

fn void mixed_call_argument_budget_is_64() @test {
	prepare_checker(mixed_call_boundary_program(64));
	assert(call_arg_count == 64 && procs[0].param_count == 64);
	for (int i = 0; i < 64; i++) {
		assert(call_args[i].kind == proc_params[i].kind);
	}
	free_checker();
	expect_layout_error(mixed_call_boundary_program(65), 6, "STRUCT",
		"call packed: got 65 arguments, want 64");
}


fn void value_actual_with_same_named_mediator_uses_value_namespace() @test {
	prepare_checker("res raw, field, 8\nmed raw_m, raw, field\nproc id(value):\n"
		"ret value\nmov raw_m, 7\ncall result, id(raw_m)\nprint result\nret\n");
	int value = value_find("raw_m", 0);
	assert(value >= 0 && call_arg_count == 1);
	assert(call_args[0].kind == ProcParamKind.VALUE && call_args[0].value == value);
	assert(call_args[0].med == -1);
	free_checker();
}
