module rez3asm;

fn ValueId new_procedure_test_value(int block, String name) {
    ValueId id = value_new(ValueKind.RUNTIME, ScalarType.NONE, block, name);
    assert(id >= 0);
    return id;
}

fn ProcParam make_procedure_value_param(String name, ValueId value) {
    return {
        .name = name,
        .line = 1,
        .name_column = 5,
        .kind = ProcParamKind.VALUE,
        .value = value,
        .med = -1,
        .layout = -1
    };
}

fn ProcParamKind invalid_procedure_param_kind() {
    char ordinal = 2;
    return bitcast(ordinal, ProcParamKind);
}

fn void attach_one_procedure_param(int proc) {
    procs[proc].first_param = (int)proc_params.len() - 1;
    procs[proc].param_count = 1;
}

fn void expect_procedure_struct_error(String message) {
    verify_model();
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == message);
}

fn void expect_reserved_lifecycle_name(String name) {
    start_invalid_layout(string::tformat("proc %s:\n    ret\nret\n", name));
    assert(violations == 2 && lsp_diags.len() == 2);
    assert(lsp_diags[0].line == 1 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == string::tformat(
        "procedure name %s collides with lib host API", name));
    assert(lsp_diags[1].line == 3 && lsp_diags[1].rule == "STRUCT");
    assert(lsp_diags[1].msg == "code after top-level ret");
    free_checker();
}

fn void context_init_is_reserved_before_library_emission() @test {
    expect_reserved_lifecycle_name("context_init");
}

fn void context_reset_is_reserved_before_library_emission() @test {
    expect_reserved_lifecycle_name("context_reset");
}

fn void procedure_formals_use_real_entry_values_and_scoped_lookup() @test {
    prepare_checker("proc first:\nret\nproc second:\nret\ncall second\nret\n");
    assert(PROC_PARAM_MAX == 64);
    ValueId input = new_procedure_test_value(procs[0].block, "input");
    proc_params.push(make_procedure_value_param("input", input));
    attach_one_procedure_param(0);
    procs[1].first_param = (int)proc_params.len();
    assert(proc_params[0].med == -1);
    assert(proc_params[0].layout == -1);
    assert(proc_value_param(input, 1) == 0);
    assert(proc_value_param(input, 2) == -1);
    assert(proc_value_param(-1, 1) == -1);
    verify_model();
    assert(violations == 0 && lsp_diags.len() == 0);
    free_checker();
}

fn void legacy_procedures_initialize_empty_signature_metadata() @test {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    assert(procs[0].first_param == 0);
    assert(procs[0].param_count == 0);
    assert(!procs[0].returns_value);
    assert(instrs.len() == 3);
    assert(instrs[0].op == Op.RET && instrs[0].a == -1);
    assert(instrs[1].op == Op.CALL);
    assert(instrs[1].a == -1 && instrs[1].b == 0 && instrs[1].c == 0);
    assert(instrs[2].op == Op.RET && instrs[2].a == -1);
    assert(call_arg_count == 0);
    free_checker();
}

fn void procedure_call_reset_drops_all_ordered_metadata() @test {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    ValueId input = new_procedure_test_value(procs[0].block, "input");
    proc_params.push(make_procedure_value_param("input", input));
    call_args[0] = { .kind = ProcParamKind.VALUE, .value = input, .med = -1 };
    call_arg_count = 1;
    reset_procedure_calls();
    assert(proc_params.len() == 0);
    assert(call_arg_count == 0);
    proc_params.push(make_procedure_value_param("input", input));
    call_arg_count = 1;
    reset_state();
    assert(proc_params.len() == 0);
    assert(call_arg_count == 0);
    free_checker();
}

fn void procedure_parameter_budget_covers_the_combined_ordered_list() @test {
    prepare_checker("proc p:\nret\nret\n");
    procs[0].first_param = 0;
    for (int i = 0; i < PROC_PARAM_MAX; i++) {
        String name = string::tformat("p%d", i);
        ValueId value = new_procedure_test_value(procs[0].block, name);
        proc_params.push(make_procedure_value_param(name, value));
    }
    procs[0].param_count = PROC_PARAM_MAX;
    verify_model();
    assert(violations == 0 && lsp_diags.len() == 0);
    proc_params.push({
        .name = "reserved",
        .line = 1,
        .kind = ProcParamKind.MEDIATOR,
        .value = -1,
        .med = -1,
        .layout = -1
    });
    procs[0].param_count = PROC_PARAM_MAX + 1;
    expect_procedure_struct_error("invalid procedure parameter range");
    free_checker();
}

fn void check_invalid_procedure_param_range(int first, int count) {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    procs[0].first_param = first;
    procs[0].param_count = count;
    expect_procedure_struct_error("invalid procedure parameter range");
    free_checker();
}

fn void verifier_rejects_malformed_procedure_parameter_ranges() @test {
    check_invalid_procedure_param_range(-1, 0);
    check_invalid_procedure_param_range(0, -1);
    check_invalid_procedure_param_range(1, 0);
    check_invalid_procedure_param_range(0, 1);
}

fn void verifier_rejects_invalid_procedure_parameter_kind() @test {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    ValueId input = new_procedure_test_value(procs[0].block, "input");
    proc_params.push(make_procedure_value_param("input", input));
    attach_one_procedure_param(0);
    proc_params[0].kind = invalid_procedure_param_kind();
    expect_procedure_struct_error("invalid procedure parameter kind");
    free_checker();
}

fn void verifier_rejects_invalid_procedure_parameter_value() @test {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    ValueId input = new_procedure_test_value(procs[0].block, "input");
    proc_params.push(make_procedure_value_param("input", input));
    attach_one_procedure_param(0);
    proc_params[0].value = -1;
    expect_procedure_struct_error("invalid procedure parameter value");
    free_checker();
}

fn void check_invalid_call_argument_range(int first, int count) {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    instrs[1].b = first;
    instrs[1].c = count;
    expect_procedure_struct_error("invalid call argument range");
    free_checker();
}

fn void verifier_rejects_malformed_call_argument_ranges() @test {
    check_invalid_call_argument_range(-1, 0);
    check_invalid_call_argument_range(0, -1);
    check_invalid_call_argument_range(1, 0);
    check_invalid_call_argument_range(0, 1);
}

fn void prepare_call_argument() {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    ValueId actual = new_procedure_test_value(0, "actual");
    call_args[0] = { .kind = ProcParamKind.VALUE, .value = actual, .med = -1 };
    call_arg_count = 1;
    instrs[1].b = 0;
    instrs[1].c = 1;
}

fn void verifier_rejects_invalid_call_argument_kind() @test {
    prepare_call_argument();
    call_args[0].kind = invalid_procedure_param_kind();
    expect_procedure_struct_error("invalid call argument kind");
    free_checker();
}

fn void verifier_rejects_invalid_call_argument_value() @test {
    prepare_call_argument();
    call_args[0].value = -1;
    expect_procedure_struct_error("invalid call argument value");
    free_checker();
}

fn void verifier_rejects_invalid_call_result_reference() @test {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    instrs[1].a = -2;
    expect_procedure_struct_error("invalid call result value");
    free_checker();
}

fn void verifier_rejects_invalid_return_value_reference() @test {
    prepare_checker("proc p:\nret\ncall p\nret\n");
    instrs[0].a = -2;
    expect_procedure_struct_error("invalid return value");
    free_checker();
}

fn void prepare_value_call() {
    prepare_checker("proc id(a):\nret a\nmov input, 7\ncall result, id(input)\n"
        "print result\nret\n");
}

fn void verifier_rejects_duplicate_formal_names_with_distinct_values() @test {
    prepare_checker("proc p(a, b):\nadd sum, a, b\nret sum\n"
        "mov input, 1\ncall result, p(input, input)\nret\n");
    proc_params[1].name = proc_params[0].name;
    expect_procedure_struct_error("invalid procedure parameter scope");
    free_checker();
}

fn void verifier_rejects_unattached_procedure_parameters() @test {
    prepare_value_call();
    ValueId extra = new_procedure_test_value(procs[0].block, "extra");
    proc_params.push(make_procedure_value_param("extra", extra));
    expect_procedure_struct_error("invalid procedure parameter range");
    free_checker();
}

fn void verifier_rejects_reserved_value_formal_metadata() @test {
    prepare_value_call();
    proc_params[0].med = 0;
    expect_procedure_struct_error("invalid procedure parameter metadata");
    free_checker();
}

fn void verifier_accepts_symbolic_mediator_formal_structure() @test {
    prepare_checker("proc consume(value, med input_m:rw):\nret\nret\n");
    assert(proc_params[1].kind == ProcParamKind.MEDIATOR);
    assert(proc_params[1].value == -1 && proc_params[1].med == 0);
    verify_model();
    assert(violations == 0 && lsp_diags.len() == 0);
    free_checker();
}

fn void verifier_rejects_non_runtime_call_actuals() @test {
    prepare_checker("comptime C:i64 = 1\nproc id(a):\nret a\n"
        "mov input, 7\ncall result, id(input)\nret\n");
    call_args[0].value = value_find("C", 0);
    expect_procedure_struct_error("invalid call argument value");
    free_checker();
}

fn void verifier_rejects_cross_scope_call_actuals() @test {
    prepare_value_call();
    call_args[0].value = proc_params[0].value;
    expect_procedure_struct_error("invalid call argument value");
    free_checker();
}

fn void verifier_rejects_reserved_call_argument_metadata() @test {
    prepare_value_call();
    call_args[0].med = 1;
    expect_procedure_struct_error("invalid call argument value");
    free_checker();
}

fn void prepare_mediator_actual_call() {
    prepare_checker("layout Entry: value:i64\nlayout Other: value:i64\n"
        "res entries, field, Entry[2]\nres others, field, Other[2]\n"
        "med entries_m, entries, field\nmed other_m, others, field\n"
        "proc consume(value, med input_m:rw:Entry):\nret\n"
        "mov input, 7\ncall consume(input, entries_m)\nret\n");
}

fn void verifier_accepts_mediator_actual_structure() @test {
    prepare_mediator_actual_call();
    assert(call_arg_count == 2 && call_args[0].kind == ProcParamKind.VALUE);
    assert(call_args[0].med == -1 && call_args[1].kind == ProcParamKind.MEDIATOR);
    assert(call_args[1].value == -1 && call_args[1].med == 0);
    verify_model();
    assert(violations == 0 && lsp_diags.len() == 0);
    free_checker();
}

fn void verifier_rejects_wrong_mediator_actual_kind() @test {
    prepare_mediator_actual_call();
    call_args[0].kind = ProcParamKind.MEDIATOR;
    call_args[0].value = -1;
    call_args[0].med = call_args[1].med;
    expect_procedure_struct_error("invalid call argument signature");
    free_checker();
}

fn void verifier_rejects_wrong_mediator_actual_layout() @test {
    prepare_mediator_actual_call();
    call_args[1].med = 1;
    expect_procedure_struct_error("invalid call argument layout");
    free_checker();
}

fn void verifier_rejects_invalid_mediator_actual_substitution() @test {
    prepare_mediator_actual_call();
    call_args[1].med = proc_params[1].med;
    expect_procedure_struct_error("invalid call argument substitution");
    free_checker();
}

fn void verifier_rejects_wrong_mediator_actual_capability() @test {
    prepare_checker("layout Entry: value:i64\nres entries, field, Entry[2]\n"
        "med entries_m, entries, field\nproc leaf(med input_m:rw:Entry):\nret\n"
        "proc middle(med input_m:rw:Entry):\ncall leaf(input_m)\nret\n"
        "call middle(entries_m)\nret\n");
    proc_params[1].read_only = true;
    meds[proc_params[1].med].read_only = true;
    expect_procedure_struct_error("invalid call argument capability");
    free_checker();
}

fn void verifier_rejects_cross_scope_return_values() @test {
    prepare_value_call();
    instrs[0].a = value_find("input", 0);
    expect_procedure_struct_error("invalid return value");
    free_checker();
}

fn void verifier_rejects_direct_recursion_in_rzir() @test {
    prepare_checker("proc first:\nret\nproc second:\ncall first\nret\ncall second\nret\n");
    instrs[1].x = 1;
    expect_procedure_struct_error("invalid call procedure reference");
    free_checker();
}

fn void verifier_rejects_self_recursion_with_main_caller_metadata() @test {
    prepare_checker("proc first:\nret\nproc second:\ncall first\nret\ncall second\nret\n");
    instrs[1].x = 1;
    instrs[1].func = 0;
    expect_procedure_struct_error("invalid RZIR instruction index");
    free_checker();
}

fn void verifier_rejects_valued_main_return_with_procedure_caller_metadata() @test {
    prepare_value_call();
    instrs[4].func = 1;
    instrs[4].a = value_find("result", 0);
    expect_procedure_struct_error("invalid RZIR instruction index");
    free_checker();
}

fn void verifier_rejects_forward_procedure_references_in_rzir() @test {
    prepare_value_call();
    procs[0].line = instrs[2].line;
    expect_procedure_struct_error("invalid call procedure reference");
    free_checker();
}

fn void verifier_rejects_out_of_range_procedure_references() @test {
    prepare_value_call();
    instrs[2].x = (int)procs.len();
    expect_procedure_struct_error("invalid RZIR instruction index");
    free_checker();
}

fn void verifier_rejects_wrong_call_argument_count() @test {
    prepare_checker("proc p(a, b):\nadd sum, a, b\nret sum\n"
        "mov input, 1\ncall result, p(input, input)\nret\n");
    instrs[3].c = 1;
    expect_procedure_struct_error("invalid call argument count");
    free_checker();
}

fn void verifier_rejects_out_of_range_call_result() @test {
    prepare_value_call();
    instrs[2].a = (int)values.len();
    expect_procedure_struct_error("invalid call result value");
    free_checker();
}

fn void verifier_rejects_missing_value_return() @test {
    prepare_value_call();
    instrs[0].a = -1;
    expect_procedure_struct_error("invalid return arity");
    free_checker();
}

fn void verifier_rejects_unexpected_value_return() @test {
    prepare_value_call();
    procs[0].returns_value = false;
    instrs[0].a = -1;
    expect_procedure_struct_error("invalid call result arity");
    free_checker();
}

fn void verifier_rejects_value_return_from_void_rzir() @test {
    prepare_checker("proc p:\nmov local, 1\nret\ncall p\nret\n");
    instrs[1].a = value_find("local", procs[0].block);
    expect_procedure_struct_error("invalid return arity");
    free_checker();
}

fn void verifier_rejects_call_result_redefining_a_formal() @test {
    prepare_checker("proc answer():\nmov value, 1\nret value\n"
        "proc id(a):\ncall result, answer()\nret a\n"
        "mov input, 2\ncall output, id(input)\nret\n");
    instrs[2].a = proc_params[procs[1].first_param].value;
    expect_procedure_struct_error("runtime value has multiple RZIR definitions");
    free_checker();
}

fn void verifier_rejects_missing_terminal_return_in_rzir() @test {
    prepare_value_call();
    instrs[0].op = Op.MOV;
    expect_procedure_struct_error("invalid procedure return metadata");
    free_checker();
}

fn void verifier_rejects_multiple_terminal_returns_in_rzir() @test {
    prepare_checker("proc p:\nmov local, 1\nprint local\nret\ncall p\nret\n");
    instrs[1].op = Op.RET;
    instrs[1].a = -1;
    expect_procedure_struct_error("invalid procedure return metadata");
    free_checker();
}

fn void prepare_forwarding_mutation_matrix() {
    prepare_checker("layout Entry: value:i64\nlayout Other: value:i64\n"
        "res entries, field, Entry[4]\nres others, field, Other[4]\n"
        "med entries_m, entries, field\nmed other_m, others, field\n"
        "proc leaf(tag, med input_m:rw:Entry):\nret\n"
        "proc middle(med input_m:rw:Entry, tag):\ncall leaf(tag, input_m)\nret\n"
        "proc outer(tag, med input_m:rw:Entry):\ncall middle(input_m, tag)\nret\n"
        "mov tag, 1\ncall outer(tag, entries_m)\nret\n");
    assert(proc_params.len() == 6 && call_arg_count == 6);
}

fn void verifier_rejects_wrong_actuals_across_mixed_forwarding_chains() @test {
    prepare_forwarding_mutation_matrix();
    call_args[1].kind = ProcParamKind.VALUE;
    call_args[1].value = call_args[0].value;
    call_args[1].med = -1;
    expect_procedure_struct_error("invalid call argument signature");
    free_checker();
    prepare_forwarding_mutation_matrix();
    call_args[1].med = proc_params[1].med;
    expect_procedure_struct_error("invalid call argument substitution");
    free_checker();
    prepare_forwarding_mutation_matrix();
    call_args[5].med = 1;
    expect_procedure_struct_error("invalid call argument layout");
    free_checker();
    prepare_forwarding_mutation_matrix();
    proc_params[2].read_only = true;
    meds[proc_params[2].med].read_only = true;
    expect_procedure_struct_error("invalid call argument capability");
    free_checker();
}

fn void verifier_rejects_mediator_metadata_in_mixed_value_slots() @test {
    prepare_forwarding_mutation_matrix();
    proc_params[0].layout = 0;
    expect_procedure_struct_error("invalid procedure parameter metadata");
    free_checker();
    prepare_forwarding_mutation_matrix();
    call_args[0].med = proc_params[2].med;
    expect_procedure_struct_error("invalid call argument value");
    free_checker();
}
