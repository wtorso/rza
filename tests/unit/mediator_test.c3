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

fn void dynamic_typed_access_offsets_accept_concrete_and_symbolic() @test {
	prepare_checker("layout Entry: value:i64\nres entries, field, Entry[2]\n"
		"med entries_m, entries, field\nproc generic(index, med input_m:rw:Entry):\n"
		"load result, [input_m + index].value\nret result\nmov index, 1\n"
		"call answer, generic(index, entries_m)\n"
		"load concrete, [entries_m + index].value\nret\n");
	bool concrete = false;
	bool symbolic = false;
	for (sz i = 0; i < instrs.len(); i++) {
		Instr* ins = &instrs[i];
		if (ins.op != Op.LOAD || ins.c < 0 || ins.y < 0) continue;
		DString offset = dstring::temp();
		append_access_offset(&offset, ins);
		String expected = string::tformat("(uint64_t)%s * 8 + 0", value_cname(ins.c));
		assert(offset.str_view() == expected);
		if (med_concrete_cell(ins.x) >= 0) concrete = true;
		if (med_has_symbolic_extent(ins.x)) symbolic = true;
	}
	assert(concrete && symbolic);
	g_lib_mode = false;
	assert(emit().len > 0 && violations == 0);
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
	assert(med_is_formal_root(0) && !med_is_formal_root(3));
	assert(!med_is_formal_root(4) && med_has_symbolic_extent(4));
	assert(!med_is_formal_root(-1) && !med_is_formal_root((int)meds.len()));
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

fn void c_emission_opens_only_direct_mediator_formals() @test {
	prepare_checker("proc p(med input_m:ro):\nret\nret\n");
	g_lib_mode = false;
	String code = emit();
	assert(code.len > 0 && violations == 0);
	assert(code.contains("static bool p_p(RzaContext *ctx, RezCellMed m_Pp_0)"));
	free_checker();
	prepare_checker("proc p(med input_m:ro):\nret\nret\n");
	g_lib_mode = true;
	code = emit("mediator.rza.h");
	assert(code.len > 0 && violations == 0 && lsp_diags.len() == 0);
	assert(code.contains("static bool p_p(RzaContext *ctx, RezCellMed m_Pp_0)"));
	assert(code.contains("RzaResult rza_p(RzaContext *ctx, RzaMediator m_Pp_0)"));
	free_checker();
}


fn void prepare_formal_cascade_case() {
	prepare_checker("res live, field, 8\nmed live_m, live, field\n"
		"cav temporary, field\nres dead, temporary, 8\nmed dead_m, dead, temporary\n"
		"proc generic(med input_m:rw):\n"
		"casc work: input_m -> out[field]\nmov one, 1\nstore [input_m + 0], one\n"
		"endc\nret\ndecay temporary\nret\n");
	assert(meds.len() == 3 && cascades.len() == 1);
	assert(cascades[0].med_idxs[0] == 2 && meds[2].gen == 0);
}

fn void formal_sync_cascade_uses_runtime_liveness() @test {
	prepare_formal_cascade_case();
	assert(!med_statically_dead(0) && med_statically_dead(1));
	assert(!med_statically_dead(2));
	String code = emit();
	assert(code.len > 0 && violations == 0);
	assert(code.contains("void *p_input_m = rez_deref_cell(m_Pgeneric_0);"));
	assert(code.contains("rez3asm_abort(ctx, 7, \"work\", \"input_m\");"));
	free_checker();
}

fn void verifier_rejects_invalid_formal_cascade_input_index() @test {
	prepare_formal_cascade_case();
	cascades[0].med_idxs[0] = (int)meds.len();
	expect_formal_struct_error("invalid cascade input mediator");
}

fn void prepare_async_requirement_case() {
	prepare_checker("res rooted, field, 8\nmed rooted_m, rooted, field\n"
		"proc leaf(med input_m:ro):\nacasc capture: input_m -> capture_out\n"
		"load value, [input_m + 0]\nendc\nret\n"
		"proc middle(med input_m:ro):\ncall leaf(input_m)\nret\n"
		"proc outer(med input_m:ro):\ncall middle(input_m)\nret\n"
		"call outer(rooted_m)\nret\n");
	assert(meds.len() == 4 && proc_params.len() == 3 && cells.len() == 2);
}

fn void async_requirements_propagate_through_two_forwarding_levels() @test {
	prepare_async_requirement_case();
	assert(proc_params[0].requires_field_root);
	assert(proc_params[1].requires_field_root && proc_params[2].requires_field_root);
	assert(med_has_field_root(0) && !med_has_field_root(1));
	assert(!med_has_field_root(-1) && !med_has_field_root((int)meds.len()));
	assert(check_async_mediator_actual(0, 0, 0, 13));
	assert(cells[0].async_site == -1 && cells[1].async_site == 0);
	assert(cascades[0].out_cell == 1 && cascades[0].med_idxs[0] == 1);
	free_checker();
}

fn void async_capture_through_formal_view_marks_its_root() @test {
	prepare_checker("proc generic(med input_m:ro):\n"
		"view window_m, input_m, 0, 8\nacasc capture: window_m -> out\n"
		"load value, [window_m + 0]\nendc\nret\nret\n");
	assert(proc_params.len() == 1 && proc_params[0].requires_field_root);
	assert(meds.len() == 2 && meds[1].view_source == 0 && meds[1].root == 0);
	assert(!med_has_field_root(1) && cells[0].async_site == 0);
	free_checker();
}

fn void verifier_rejects_missing_async_field_root_requirements() @test {
	for (int i = 0; i < 3; i++) {
		prepare_async_requirement_case();
		proc_params[i].requires_field_root = false;
		expect_formal_struct_error("missing async field-root requirement");
	}
}

fn void verifier_rejects_invalid_async_out_allocation_sites() @test {
	prepare_async_requirement_case();
	cells[0].async_out = true;
	expect_formal_struct_error("cell rooted has invalid async allocation site");
	prepare_async_requirement_case();
	cells[1].async_site = -1;
	expect_formal_struct_error("cell capture_out has invalid async allocation site");
	prepare_async_requirement_case();
	cells[0].async_site = 0;
	expect_formal_struct_error("cell rooted has invalid async allocation site");
}

fn void verifier_rejects_async_requirement_on_value_parameter() @test {
	prepare_checker("proc generic(value, med input_m:ro):\n"
		"acasc capture: input_m -> out\nendc\nret\nret\n");
	proc_params[0].requires_field_root = true;
	expect_formal_struct_error("invalid procedure parameter metadata");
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

fn void assert_alias(int left, int right, int call, AliasRelation want) {
	AliasProof proof = med_alias_proof(left, right, call);
	assert(proof.relation == want);
	assert(proof.left == left && proof.right == right && proof.call == call);
	assert(med_alias_proof_valid(proof, left, right, call));
}

fn void checked_region_arithmetic_uses_uint128_boundaries() @test {
	uint128 maximum = ~((uint128)0);
	uint128 result = 0;
	assert(region_add(5, 7, &result) && result == 12);
	assert(region_add(maximum, 0, &result) && result == maximum);
	assert(region_add(maximum - 1, 1, &result) && result == maximum);
	assert(!region_add(maximum, 1, &result));
	assert(region_mul(0, maximum, &result) && result == 0);
	assert(region_mul(6, 7, &result) && result == 42);
	assert(region_mul(maximum, 1, &result) && result == maximum);
	assert(region_mul(maximum / 2, 2, &result) && result == maximum - 1);
	assert(!region_mul(maximum, 2, &result));
	assert(!region_mul(maximum / 2 + 1, 2, &result));
}

fn void concrete_alias_regions_use_roots_and_checked_byte_extents() @test {
	prepare_checker("layout Entry: value:i64\nres a, field, Entry[8]\n"
		"res b, field, Entry[8]\nmed a_m, a, field\nmed b_m, b, field\n"
		"mov offset, 3\nview whole_m, a_m, 0, 8\nview head_m, a_m, 0, 4\n"
		"view tail_m, a_m, 4, 4\nview overlap_m, a_m, 3, 3\n"
		"view subset_m, a_m, 1, 2\nview nested_m, subset_m, 0, 1\n"
		"view dynamic_offset_m, a_m, offset, 2\n"
		"view dynamic_length_m, a_m, 0, offset\nview empty_m, a_m, 2, 0\n"
		"view empty_again_m, a_m, 2, 0\nret\n");
	int a = find_med("a_m", 0);
	int b = find_med("b_m", 0);
	int whole = find_med("whole_m", 0);
	int head = find_med("head_m", 0);
	int tail = find_med("tail_m", 0);
	int overlap = find_med("overlap_m", 0);
	int subset = find_med("subset_m", 0);
	int nested = find_med("nested_m", 0);
	int dynamic_offset = find_med("dynamic_offset_m", 0);
	int dynamic_length = find_med("dynamic_length_m", 0);
	int empty = find_med("empty_m", 0);
	int empty_again = find_med("empty_again_m", 0);
	assert(cells[meds[a].root].home == cells[meds[b].root].home);
	assert_alias(a, b, -1, AliasRelation.NO_ALIAS);
	assert_alias(a, a, -1, AliasRelation.MUST_ALIAS);
	assert_alias(a, whole, -1, AliasRelation.MUST_ALIAS);
	assert_alias(head, tail, -1, AliasRelation.NO_ALIAS);
	assert_alias(head, overlap, -1, AliasRelation.MAY_ALIAS);
	assert_alias(head, subset, -1, AliasRelation.MAY_ALIAS);
	assert_alias(subset, nested, -1, AliasRelation.MAY_ALIAS);
	assert_alias(head, nested, -1, AliasRelation.MAY_ALIAS);
	assert_alias(a, dynamic_offset, -1, AliasRelation.MAY_ALIAS);
	assert_alias(a, dynamic_length, -1, AliasRelation.MAY_ALIAS);
	assert_alias(dynamic_offset, dynamic_length, -1, AliasRelation.MAY_ALIAS);
	assert_alias(empty, empty, -1, AliasRelation.MAY_ALIAS);
	assert_alias(empty, empty_again, -1, AliasRelation.MAY_ALIAS);
	assert_alias(empty, b, -1, AliasRelation.NO_ALIAS);
	free_checker();
}

fn void prepare_alias_call_case() {
	prepare_checker("layout Entry: value:i64\nres a, field, Entry[8]\n"
		"res b, field, Entry[8]\nmed a_m, a, field\nmed b_m, b, field\n"
		"view a_head_m, a_m, 0, 4\nview a_tail_m, a_m, 4, 4\n"
		"view a_same_m, a_m, 0, 4\nview a_overlap_m, a_m, 3, 3\n"
		"view a_empty_m, a_m, 2, 0\n"
		"proc pair(med left_m:ro:Entry, med right_m:ro:Entry):\n"
		"view left_view_m, left_m, 1, 2\nview nested_m, left_view_m, 0, 1\n"
		"view right_view_m, right_m, 1, 2\nret\n"
		"proc single(med only_m:ro:Entry):\nret\n"
		"proc forward(med caller_left_m:rw:Entry, med caller_right_m:rw:Entry):\n"
		"call pair(caller_left_m, caller_left_m)\n"
		"call pair(caller_left_m, caller_right_m)\nret\n"
		"call pair(a_m, a_m)\ncall pair(a_m, b_m)\n"
		"call pair(a_head_m, a_tail_m)\ncall pair(a_head_m, a_same_m)\n"
		"call pair(a_head_m, a_overlap_m)\ncall pair(a_empty_m, a_empty_m)\n"
		"call single(a_m)\ncall forward(a_m, a_m)\ncall forward(a_m, b_m)\nret\n");
}

fn int alias_call_at_line(int line) {
	for (sz i = 0; i < instrs.len(); i++) {
		if (instrs[i].op == Op.CALL && instrs[i].line == line) return (int)i;
	}
	return -1;
}

fn int alias_formal_med(int proc, int position) {
	return proc_params[(sz)(procs[(sz)proc].first_param + position)].med;
}

fn void generic_formal_and_derived_views_remain_conservative() @test {
	prepare_alias_call_case();
	int a = find_med("a_m", 0);
	int left = alias_formal_med(0, 0);
	int right = alias_formal_med(0, 1);
	int left_view = find_med("left_view_m", 1);
	int right_view = find_med("right_view_m", 1);
	assert_alias(left, right, -1, AliasRelation.MAY_ALIAS);
	assert_alias(left, a, -1, AliasRelation.MAY_ALIAS);
	assert_alias(left_view, right_view, -1, AliasRelation.MAY_ALIAS);
	assert_alias(left_view, a, -1, AliasRelation.MAY_ALIAS);
	free_checker();
}

fn void callsite_alias_proofs_are_ordered_and_local() @test {
	prepare_alias_call_case();
	int left = alias_formal_med(0, 0);
	int right = alias_formal_med(0, 1);
	int left_view = find_med("left_view_m", 1);
	int nested = find_med("nested_m", 1);
	int right_view = find_med("right_view_m", 1);
	int same = alias_call_at_line(22);
	int different = alias_call_at_line(23);
	int disjoint = alias_call_at_line(24);
	int identical = alias_call_at_line(25);
	int overlap = alias_call_at_line(26);
	int empty = alias_call_at_line(27);
	assert(same >= 0 && different >= 0 && disjoint >= 0 && identical >= 0);
	assert(overlap >= 0 && empty >= 0);
	assert_alias(left, right, same, AliasRelation.MUST_ALIAS);
	assert_alias(left, right, different, AliasRelation.NO_ALIAS);
	assert_alias(left, right, disjoint, AliasRelation.NO_ALIAS);
	assert_alias(left, right, identical, AliasRelation.MUST_ALIAS);
	assert_alias(left, right, overlap, AliasRelation.MAY_ALIAS);
	assert_alias(left, right, empty, AliasRelation.MAY_ALIAS);
	assert_alias(left_view, right_view, same, AliasRelation.MUST_ALIAS);
	assert_alias(left_view, right_view, different, AliasRelation.NO_ALIAS);
	assert_alias(left_view, right_view, disjoint, AliasRelation.NO_ALIAS);
	assert_alias(left_view, nested, same, AliasRelation.MAY_ALIAS);
	free_checker();
}

fn void forwarded_formals_stop_after_one_call_substitution() @test {
	prepare_alias_call_case();
	int left = alias_formal_med(0, 0);
	int right = alias_formal_med(0, 1);
	int caller_left = alias_formal_med(2, 0);
	int caller_right = alias_formal_med(2, 1);
	int repeated = alias_call_at_line(19);
	int distinct = alias_call_at_line(20);
	int top_same = alias_call_at_line(29);
	int top_different = alias_call_at_line(30);
	assert(repeated >= 0 && distinct >= 0 && top_same >= 0 && top_different >= 0);
	assert_alias(left, right, repeated, AliasRelation.MAY_ALIAS);
	assert_alias(left, right, distinct, AliasRelation.MAY_ALIAS);
	assert_alias(caller_left, caller_right, top_same, AliasRelation.MUST_ALIAS);
	assert_alias(caller_left, caller_right, top_different, AliasRelation.NO_ALIAS);
	free_checker();
}

fn void forged_and_wrong_context_alias_proofs_are_rejected() @test {
	prepare_alias_call_case();
	int left = alias_formal_med(0, 0);
	int right = alias_formal_med(0, 1);
	int same = alias_call_at_line(22);
	int different = alias_call_at_line(23);
	int wrong_callee = alias_call_at_line(28);
	AliasProof proof = med_alias_proof(left, right, same);
	assert(!med_alias_proof_valid(proof, left, right, different));
	assert(!med_alias_proof_valid(proof, right, left, same));
	assert(!med_alias_proof_valid(proof, left, right, -1));
	AliasProof forged = proof;
	forged.relation = AliasRelation.NO_ALIAS;
	assert(!med_alias_proof_valid(forged, left, right, same));
	forged = med_alias_proof(left, right, different);
	forged.relation = AliasRelation.MUST_ALIAS;
	assert(!med_alias_proof_valid(forged, left, right, different));
	AliasProof wrong = med_alias_proof(left, right, wrong_callee);
	assert(wrong.relation == AliasRelation.MAY_ALIAS);
	assert(!med_alias_proof_valid(wrong, left, right, wrong_callee));
	assert(!med_alias_proof_valid(proof, left, right, -2));
	assert(!med_alias_proof_valid(proof, left, right, (int)instrs.len()));
	assert(!med_alias_proof_valid(proof, -1, right, same));
	free_checker();
}

fn void mixed_actual_order_changes_formal_view_alias_relation() @test {
	prepare_checker("layout Entry: value:i64\nres a, field, Entry[8]\n"
		"med a_m, a, field\nview head_m, a_m, 0, 4\nview late_m, a_m, 2, 6\n"
		"proc ordered(tag, med left_m:ro:Entry, med right_m:ro:Entry):\n"
		"view left_view_m, left_m, 0, 2\nview right_view_m, right_m, 2, 2\nret\n"
		"mov tag, 7\ncall ordered(tag, head_m, late_m)\n"
		"call ordered(tag, late_m, head_m)\nret\n");
	int left = find_med("left_view_m", 1);
	int right = find_med("right_view_m", 1);
	int original = alias_call_at_line(11);
	int swapped = alias_call_at_line(12);
	assert(left >= 0 && right >= 0 && original >= 0 && swapped >= 0);
	assert_alias(left, right, original, AliasRelation.NO_ALIAS);
	assert_alias(left, right, swapped, AliasRelation.MUST_ALIAS);
	AliasProof proof = med_alias_proof(left, right, original);
	assert(!med_alias_proof_valid(proof, left, right, swapped));
	AliasProof forged = med_alias_proof(left, right, swapped);
	forged.relation = AliasRelation.NO_ALIAS;
	assert(!med_alias_proof_valid(forged, left, right, swapped));
	free_checker();
}

fn void prepare_mixed_async_view_chain() {
	prepare_checker("layout Entry: value:i64\nres rooted, field, Entry[2]\n"
		"med rooted_m, rooted, field\nview rooted_view_m, rooted_m, 0, 2\n"
		"proc leaf(tag, med input_m:ro:Entry):\nview window_m, input_m, 0, 1\n"
		"acasc capture: window_m -> capture_out\nendc\nret\n"
		"proc middle(med input_m:ro:Entry, tag):\ncall leaf(tag, input_m)\nret\n"
		"proc outer(tag, med input_m:ro:Entry):\ncall middle(input_m, tag)\nret\n"
		"mov tag, 1\ncall outer(tag, rooted_view_m)\nawait done\nret\n");
	assert(proc_params[1].requires_field_root);
	assert(proc_params[2].requires_field_root && proc_params[5].requires_field_root);
}

fn void verifier_rejects_transitive_async_gap_in_mixed_view_chain() @test {
	prepare_mixed_async_view_chain();
	proc_params[2].requires_field_root = false;
	expect_formal_struct_error("missing async field-root requirement");
}

fn void verifier_rejects_out_site_gap_in_mixed_view_chain() @test {
	prepare_mixed_async_view_chain();
	int out = cascades[0].out_cell;
	assert(out >= 0 && cells[out].async_site == 0);
	cells[out].async_site = -1;
	expect_formal_struct_error("cell capture_out has invalid async allocation site");
}
