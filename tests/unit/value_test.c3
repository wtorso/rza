module rez3asm;

fn void value_ids_increase_with_storage() @test {
    prepare_checker("");
    int before = (int)values.len();
    ValueId first = value_new(ValueKind.RUNTIME, ScalarType.I64, 0, "first");
    ValueId second = value_new(ValueKind.RUNTIME, ScalarType.U32, 0, "second");
    assert(first == before);
    assert(second == first + 1);
    assert(values[first].source_name == "first");
    assert(values[second].scalar_type == ScalarType.U32);
    free_checker();
}

fn void value_names_resolve_within_their_procedure() @test {
    prepare_checker("");
    blocks.push({ .kind = 1, .aux = 0 });
    int defining_block = (int)blocks.len() - 1;
    blocks.push({ .kind = 1, .aux = 0 });
    int sibling_block = (int)blocks.len() - 1;
    blocks.push({ .kind = 1, .aux = 1 });
    int other_procedure = (int)blocks.len() - 1;
    int id = value_define("answer", defining_block, ScalarType.I64, 3);
    assert(id >= 0);
    assert(value_find("answer", defining_block) == id);
    assert(value_find("answer", sibling_block) == id);
    assert(value_find("answer", other_procedure) == -1);
    assert(value_find("missing", defining_block) == -1);
    free_checker();
}

fn void value_duplicate_destination_reports_violation() @test {
    prepare_checker("");
    int id = value_define("answer", 0, ScalarType.I64, 12);
    int duplicate = value_define("answer", 0, ScalarType.I64, 13);
    assert(id >= 0 && duplicate == -1);
    assert(violations == 1);
    assert(lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 13);
    assert(lsp_diags[0].rule == "DUP");
    assert(lsp_diags[0].msg == "duplicate value answer; original definition at line 12");
    assert((int)values.len() == id + 1);
    free_checker();
}

fn void value_constants_keep_immediate_and_scalar_type() @test {
    prepare_checker("");
    int id = value_new(ValueKind.CONSTANT, ScalarType.I32, 0, "N");
    values[id].immediate = immediate_from_i64(41);
    assert(values[id].kind == ValueKind.CONSTANT);
    assert(values[id].scalar_type == ScalarType.I32);
    assert(values[id].immediate.bits == 41);
    assert(values[id].immediate.literal_kind == LiteralKind.DECIMAL);
    free_checker();
}

fn void value_ids_start_without_legacy_predefinitions() @test {
    prepare_checker("mov first, 1\nmov second, first\ninc third, second\n");
    assert(value_find("first", 0) == 0);
    assert(value_find("second", 0) == 1);
    assert(value_find("third", 0) == 2);
    assert(values[0].source_name == "first");
    assert(instrs[0].a == 0);
    assert(instrs[1].a == 1 && instrs[1].b == 0);
    assert(instrs[2].a == 2 && instrs[2].b == 1);
    free_checker();
}

fn void removed_register_diagnostic_is_fixed() @test {
    prepare_checker("");
    assert(parse_removed_register(7) == -1);
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 7 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "physical register syntax was removed; use named values");
    free_checker();
}

fn void value_names_coexist_across_procedures() @test {
    prepare_checker("");
    blocks.push({ .kind = 1, .aux = 0 });
    int first_block = (int)blocks.len() - 1;
    blocks.push({ .kind = 1, .aux = 1 });
    int second_block = (int)blocks.len() - 1;
    int original_count = (int)values.len();
    int first = value_define("answer", first_block, ScalarType.I64, 3);
    int second = value_define("answer", second_block, ScalarType.I32, 4);
    assert(first >= 0 && second >= 0 && first != second);
    assert(value_find("answer", first_block) == first);
    assert(value_find("answer", second_block) == second);
    assert(value_define("answer", first_block, ScalarType.I64, 5) == -1);
    assert(value_define("answer", second_block, ScalarType.I32, 6) == -1);
    assert(violations == 2 && lsp_diags.len() == 2);
    assert(lsp_diags[0].line == 5 && lsp_diags[0].rule == "DUP");
    assert(lsp_diags[0].msg == "duplicate value answer; original definition at line 3");
    assert(lsp_diags[1].line == 6 && lsp_diags[1].rule == "DUP");
    assert(lsp_diags[1].msg == "duplicate value answer; original definition at line 4");
    assert((int)values.len() == original_count + 2);
    assert(value_find("answer", first_block) == first);
    assert(value_find("answer", second_block) == second);
    free_checker();
}

fn void cascade_value_scope_uses_immutable_metadata() @test {
    prepare_checker("cav main, field\nres x, main, 8\nmed x_m, x, main\n"
        "proc p:\ncasc c: x_m -> out[main]\nendc\nret\n");
    int cascade_block = cascades[0].block;
    cur_proc = 1;
    int id = value_define("local", cascade_block, ScalarType.I64, 1);
    cur_proc = 0;
    assert(value_find("local", cascade_block) == id);
    assert(value_find("local", 0) == -1);
    free_checker();
}

fn void value_capacity_failure_is_diagnostic_and_atomic() @test {
    prepare_checker("");
    for (int i = (int)values.len(); i < NODE_MAX; i++) values.push({});
    int id = value_define("overflow", 0, ScalarType.I64, 1);
    assert(id == -1);
    assert((int)values.len() == NODE_MAX);
    check_capacity_diagnostic("too many values");
    free_checker();
}

fn void named_operands_define_once_and_resolve() @test {
    prepare_checker("mov answer, 41\nprint answer\n");
    ValueId answer = value_find("answer", 0);
    assert(answer >= 0);
    assert(instrs.len() == 2);
    assert(instrs[0].a == answer);
    assert(instrs[1].a == answer);
    op_mov("answer, 42", 3, find_op_desc("mov"));
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 3 && lsp_diags[0].rule == "DUP");
    assert(lsp_diags[0].msg == "duplicate value answer; original definition at line 1");
    assert(instrs.len() == 2);
    assert(value_find("answer", 0) == answer);
    free_checker();
}

fn void strict_read_modify_write_forms_keep_alu_semantics() @test {
    prepare_checker("mov current, 41\ninc next, current\ndec previous, next\n"
        "cinc checked, current\ncdec final, checked\n");
    assert(instrs.len() == 5);
    assert(instrs[1].op == Op.ALU3 && instrs[1].alu_op == AluOp.ADD);
    assert(instrs[2].op == Op.ALU3 && instrs[2].alu_op == AluOp.SUB);
    assert(instrs[3].op == Op.ALU3 && instrs[3].alu_op == AluOp.CADD);
    assert(instrs[4].op == Op.ALU3 && instrs[4].alu_op == AluOp.CSUB);
    assert(instrs[1].a == value_find("next", 0));
    assert(instrs[1].b == value_find("current", 0));
    assert(instrs[2].a == value_find("previous", 0));
    assert(instrs[2].b == value_find("next", 0));
    assert(instrs[3].a == value_find("checked", 0));
    assert(instrs[3].b == value_find("current", 0));
    assert(instrs[4].a == value_find("final", 0));
    assert(instrs[4].b == value_find("checked", 0));
    for (int i = 1; i < 5; i++) {
        assert(instrs[i].operand_kind == OperandKind.IMMEDIATE);
        assert(instrs[i].immediate.bits == 1);
    }
    free_checker();
}

fn void strict_values_emit_distinct_zero_initialized_locals() @test {
    prepare_checker("mov answer, 41\nprint answer\n");
    ValueId answer = value_find("answer", 0);
    assert(answer == 0);
    assert(value_cname(answer) == "v0");
    Output out;
    out.init(64, 64);
    emit_value_decl(&out, 1, answer);
    assert(!out.overflow);
    assert(out.str_view() == "    int64_t v0 = 0;\n");
    free_checker();
}


fn void check_failed_instruction_atomic(String source, String message) {
    start_invalid_layout(source);
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 1 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == message);
    assert(value_find("x", 0) == -1);
    free_checker();
}

fn void failed_named_destinations_are_atomic() @test {
    check_failed_instruction_atomic("mov x, x", "unknown value x");
    check_failed_instruction_atomic("add x, x, 1", "unknown value x");
    check_failed_instruction_atomic("add x, missing, 1", "unknown value missing");
    check_failed_instruction_atomic("load x, [missing_m + 0]",
        "load via unknown mediator missing_m");
    check_failed_instruction_atomic("cvt.u64.f32 x, missing", "unknown value missing");
    check_failed_instruction_atomic("inc x, x", "unknown value x");
    check_failed_instruction_atomic("mov.i8 x, 300", "immediate out of i8 range: 300");
    start_invalid_layout("mov x, x\nmov x, 1\n");
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 1 && lsp_diags[0].msg == "unknown value x");
    assert(value_find("x", 0) >= 0);
    assert(instrs.len() == 1);
    free_checker();
}

fn void await_defines_value_once_for_later_reads() @test {
    prepare_checker("await completed\nprint completed\n");
    ValueId completed = value_find("completed", 0);
    assert(completed >= 0);
    assert(values[completed].scalar_type == ScalarType.I64);
    assert(instrs.len() == 2);
    assert(instrs[0].op == Op.AWAIT && instrs[0].a == completed);
    assert(instrs[1].op == Op.PRINT && instrs[1].a == completed);
    op_await("completed", 3);
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 3 && lsp_diags[0].rule == "DUP");
    assert(lsp_diags[0].msg == "duplicate value completed; original definition at line 1");
    assert(instrs.len() == 2 && value_find("completed", 0) == completed);
    free_checker();
}
