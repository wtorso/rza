module rez3asm;

fn void formal_views_preserve_symbolic_lineage_and_extents() @test {
    prepare_checker("res storage, field, 32\nmed global_m, storage, field\n"
        "layout Entry: key:i64\n"
        "proc generic(offset, length, med raw_m:rw, med entries_m:ro:Entry):\n"
        "view raw_v_m, raw_m, 2, 8\nview dynamic_m, raw_v_m, offset, length\n"
        "view nested_m, dynamic_m, 1, 4\nview typed_m, entries_m, 3, 2\n"
        "view empty_m, typed_m, 2, 0\nret\nret\n");
    assert(meds.len() == 8 && cells.len() == 1 && cells[0].med_count == 1);
    assert(!med_has_symbolic_extent(0) && med_concrete_cell(0) == 0);
    for (int i = 1; i < 8; i++) {
        assert(med_has_symbolic_extent(i) && med_concrete_cell(i) == -1);
        assert(meds[i].cell == -1 && meds[i].owner == -1 && meds[i].issuer == -1);
        assert(meds[i].gen == 0 && meds[i].home_gen == 0);
    }
    assert(med_has_symbolic_extent(3) && meds[3].extent == 8);
    assert(meds[3].view_source == 1 && meds[3].root == meds[1].root);
    assert(meds[4].view_source == 3 && meds[4].extent == -1);
    assert(meds[5].view_source == 4 && meds[5].extent == 4);
    assert(meds[6].view_source == 2 && meds[6].extent == 2 && meds[6].read_only);
    assert(meds[7].view_source == 6 && meds[7].extent == 0 && meds[7].read_only);
    assert(!meds[3].read_only && !meds[4].read_only && !meds[5].read_only);
    assert(med_layout(3) == -1 && med_layout(6) == 0);
    assert(med_formal_param(3) == 2 && med_formal_param(6) == 3);
    assert(!med_has_symbolic_extent(-1) && med_concrete_cell(-1) == -1);
    free_checker();
}

fn void formal_view_length_enforces_int_representation() @test {
    prepare_checker("proc p(med input_m:ro):\n"
        "view largest_m, input_m, 0, 2147483647\nret\nret\n");
    assert(meds.len() == 2 && meds[1].extent == int::max);
    free_checker();
    start_invalid_layout("proc p(med input_m:ro):\n"
        "view oversized_m, input_m, 0, 2147483648\nret\nret\n");
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 2 && lsp_diags[0].rule == "STRUCT");
    assert(lsp_diags[0].msg == "view length out of i32 range oversized_m");
    assert(meds.len() == 1 && meds[0].extent == -1 && instrs.len() == 2);
    free_checker();
    expect_layout_error("proc p(med input_m:ro):\n"
        "view oversized_m, input_m, 0, 9223372036854775807\nret\nret\n", 2,
        "STRUCT", "view length out of i32 range oversized_m");
}

fn void formal_view_known_extents_retain_static_diagnostics() @test {
    expect_layout_error("proc p(med input_m:ro):\nview slice_m, input_m, -1, 1\n"
        "ret\nret\n", 2, "STRUCT", "view range out of bounds slice_m");
    expect_layout_error("proc p(med input_m:ro):\nview slice_m, input_m, 0, -1\n"
        "ret\nret\n", 2, "STRUCT", "view range out of bounds slice_m");
    expect_layout_error("proc p(med input_m:ro):\nview slice_m, input_m, 0, 4\n"
        "loadb result, [slice_m + 4]\nret\nret\n", 3,
        "STRUCT", "loadb out of bounds via slice_m");
    expect_layout_error("layout Entry: key:i64\nproc p(med input_m:ro:Entry):\n"
        "view slice_m, input_m, 0, 2\nload result, [slice_m + 2].key\nret\nret\n", 4,
        "STRUCT", "load element index out of bounds");
    expect_layout_error("proc p(med input_m:ro):\nview parent_m, input_m, 0, 4\n"
        "view child_m, parent_m, 1, 4\nret\nret\n", 3,
        "STRUCT", "view range out of bounds child_m");
}

fn void formal_view_capability_cannot_be_strengthened() @test {
    expect_layout_error("proc p(med input_m:ro):\nview slice_m, input_m, 0, 4\n"
        "mov value, 1\nstore [slice_m + 0], value\nret\nret\n", 4,
        "STRUCT", "proc p: store via read-only mediator slice_m");
}

fn void view_declarations_and_extents() @test {
    prepare_checker("res raw, field, 32\nmed raw_m, raw, field\n"
        "layout Entry: key:i64, value:i64\nres entries, field, Entry[4]\n"
        "med entries_m, entries, field\nmov index, 0\nview raw_v_m, raw_m, index, 8\n"
        "view nested_m, raw_v_m, 2, 3\nview entries_v_m, entries_m, 1, 2\n");
    assert(meds.len() == 5);
    assert(meds[0].view_source == -1 && meds[0].extent == 32);
    assert(meds[1].view_source == -1 && meds[1].extent == 4);
    assert(meds[2].view_source == 0 && meds[2].extent == 8);
    assert(meds[2].view_offset.value == 0);
    assert(meds[2].view_offset.operand_kind == OperandKind.VALUE);
    assert(meds[2].view_length.operand_kind == OperandKind.IMMEDIATE);
    assert(meds[2].view_length.immediate.bits == 8);
    assert(meds[3].view_source == 2 && meds[3].extent == 3);
    assert(meds[4].view_source == 1 && meds[4].extent == 2);
    assert(cells[0].med_count == 3 && cells[1].med_count == 2);
    assert(instrs[instrs.len() - 1].op == Op.VIEW);
    free_checker();
}

fn void view_dynamic_parent_and_source_decay() @test {
    prepare_checker("res raw, field, 32\nmed raw_m, raw, field\nmov index, 0\n"
        "view parent_m, raw_m, 0, index\nview child_m, parent_m, 1, 4\n"
        "cav tmp, field\nres gone, tmp, 8\nmed gone_m, gone, tmp\n"
        "decay tmp\nview dead_view_m, gone_m, 0, 1\n");
    assert(meds[1].extent == -1 && meds[2].extent == 4);
    assert(meds[4].view_source == 3);
    free_checker();
}

fn void view_access_uses_destination_extent() @test {
    expect_layout_error("res raw, field, 32\nmed raw_m, raw, field\n"
        "view raw_v_m, raw_m, 0, 4\nload result, [raw_v_m + 7]\n", 4,
        "STRUCT", "load out of bounds via raw_v_m");
    expect_layout_error("layout Entry: key:i64\nres entries, field, Entry[4]\n"
        "med entries_m, entries, field\nview entries_v_m, entries_m, 0, 2\n"
        "load result, [entries_v_m + 2].key\n", 5,
        "STRUCT", "load element index out of bounds");
}

fn void view_dynamic_length_still_rejects_index_beyond_cell() @test {
    expect_layout_error("layout Entry: key:i64\nres entries, field, Entry[2]\n"
        "med entries_m, entries, field\nmov index, 0\n"
        "view entries_v_m, entries_m, 0, index\n"
        "load result, [entries_v_m + 2].key\n", 6,
        "STRUCT", "load element index out of bounds");
}

fn void view_declaration_diagnostics() @test {
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "view missing_source_m, absent_m, 0, 1\n", 3,
        "STRUCT", "view via unknown mediator absent_m");
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "view raw_v_m, raw_m, nope, 1\n", 3,
        "STRUCT", "bad view operand nope (want i64 or named value)");
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "view raw_v_m, raw_m, -1, 1\n", 3,
        "STRUCT", "view range out of bounds raw_v_m");
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "view raw_v_m, raw_m, 7, 2\n", 3,
        "STRUCT", "view range out of bounds raw_v_m");
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "view raw_m, raw_m, 0, 1\n", 3, "DUP", "duplicate name raw_m");
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "view bad, raw_m, 0, 1\n", 3,
        "STRUCT", "mediator name bad must end with _m");
}

fn void view_cascade_and_capacity_diagnostics() @test {
    prepare_checker("res raw, field, 32\nmed raw_m, raw, field\n"
        "casc c: raw_m -> out[field]\nview raw_v_m, raw_m, 8, 8\n"
        "view nested_m, raw_v_m, 4, 4\nloadb result, [nested_m + 0]\nendc\n");
    assert(meds[1].cascade == 0 && meds[2].cascade == 0);
    free_checker();
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "acasc c: raw_m -> out\nview raw_v_m, raw_m, 0, 1\nendc\n", 4,
        "STRUCT", "op view not allowed in async cascade body (data instructions only)");
    expect_layout_error("res raw, field, 8\nmed raw_m, raw, field\n"
        "casc c: raw_m -> out[field]\nview raw_v_m, raw_m, 0, 1\nendc\n"
        "loadb result, [raw_v_m + 0]\n", 6,
        "SCOPE", "mediator raw_v_m is not visible outside its cascade");
    prepare_checker("res raw, field, 8\nmed raw_m, raw, field\n");
    cells[0].med_count = CELL_MED_MAX;
    op_view("raw_v_m, raw_m, 0, 1", 1);
    check_capacity_diagnostic("too many mediators for one cell");
    assert(meds.len() == 1 && instrs.len() == 2);
    free_checker();
}

fn void view_failed_declaration_is_atomic() @test {
    start_invalid_layout("res raw, field, 8\nmed raw_m, raw, field\n"
        "view raw_v_m, raw_m, 0, 9\n");
    assert(violations == 1 && meds.len() == 1);
    assert(cells[0].med_count == 1 && instrs.len() == 2);
    free_checker();
}
