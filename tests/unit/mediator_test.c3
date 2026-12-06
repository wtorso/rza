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

fn void formal_view_source_direct_checker_is_controlled() @test {
	prepare_checker("proc p(med input_m:ro):\nret\nret\n");
	procs[0].contracted = false;
	cur_proc = 1;
	op_view("slice_m, input_m, 0, 1", 3);
	assert(violations == 1 && lsp_diags.len() == 1);
	assert(lsp_diags[0].line == 3 && lsp_diags[0].rule == "STRUCT");
	assert(lsp_diags[0].msg == "views of mediator formals are not supported");
	assert(meds.len() == 1 && cells.len() == 0 && instrs.len() == 2);
	free_checker();
}

fn void formal_view_source_has_controlled_lsp_diagnostic() @test {
	expect_layout_error("proc p(med input_m:ro):\nview slice_m, input_m, 0, 1\nret\nret\n",
		2, "STRUCT", "views of mediator formals are not supported");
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
