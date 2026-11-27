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
    assert(lsp_diags[0].msg == "duplicate value answer");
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

fn void legacy_registers_keep_numeric_value_ids() @test {
    prepare_checker("mov %r0, 1\nmov %r1, %r0\ninc %r0\n");
    assert(value_find("%r0", 0) == 0);
    assert(value_find("%r1", 0) == 1);
    assert(values[0].source_name == "%r0");
    assert(instrs[0].a == 0);
    assert(instrs[1].a == 1 && instrs[1].b == 0);
    assert(instrs[2].a == 0 && instrs[2].b == 0);
    free_checker();
}

fn void legacy_register_aliases_keep_numeric_value_ids() @test {
    prepare_checker("mov %r09, 1\nprint %r0009\n");
    assert(instrs[0].a == 9);
    assert(instrs[1].a == 9);
    free_checker();
}
