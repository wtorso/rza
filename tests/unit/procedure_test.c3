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
    prepare_checker("proc p:\nret\ncall p\nret\n");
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
