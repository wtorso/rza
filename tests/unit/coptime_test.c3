module rez3asm;

import std::collections::list;

fn void coptime_evaluates_wrapping_comparisons_and_shifts() @test {
    prepare_checker("");
    Immediate result;
    assert(coptime_eval(ScalarType.U8, "255 + 1", 1, &result));
    assert(result.bits == 0);
    assert(coptime_eval(ScalarType.U8, "as<u8>(1 < 2)", 1, &result));
    assert(result.bits == 1);
    assert(coptime_eval(ScalarType.U8, "1 << as<i64>(3)", 1, &result));
    assert(result.bits == 8);
    assert(coptime_eval(ScalarType.I8, "-128 / 1", 1, &result));
    assert(result.bits == 0x80);
    free_checker();
}

fn void coptime_declarations_are_ordered_and_typed() @test {
    prepare_checker("coptime X:u8 = 255 + 1\n"
        "coptime FLAG:u8 = as<u8>(1 < 2)\n"
        "coptime SHIFT:u8 = 1 << as<i64>(3)\n"
        "coptime BASE:u8 = 40\ncoptime ANSWER:u8 = BASE + 2\n"
        "coptime WIDE:i16 = as<i16>(ANSWER) + 1\n");
    int x = value_find("X", 0);
    int answer = value_find("ANSWER", 0);
    int wide = value_find("WIDE", 0);
    assert(x == 0 && answer > x && wide > answer);
    assert(values[x].kind == ValueKind.CONSTANT);
    assert(values[x].scalar_type == ScalarType.U8);
    Immediate result;
    assert(value_as_immediate(x, ScalarType.U8, &result) && result.bits == 0);
    assert(value_as_immediate(answer, ScalarType.U8, &result) && result.bits == 42);
    assert(value_as_immediate(wide, ScalarType.I16, &result) && result.bits == 43);
    assert(!value_as_immediate(x, ScalarType.I64, &result));
    assert(!value_as_immediate(-1, ScalarType.U8, &result));
    assert(instrs.len() == 0);
    free_checker();
}

fn void coptime_integer_operations_match_runtime_semantics() @test {
    prepare_checker("");
    Immediate result;
    assert(coptime_eval(ScalarType.I8, "127 + 1", 1, &result));
    assert(result.bits == 0x80);
    assert(coptime_eval(ScalarType.U8, "16 * 16", 1, &result));
    assert(result.bits == 0);
    assert(coptime_eval(ScalarType.I64, "2 + 3 * 4", 1, &result));
    assert(result.bits == 14);
    assert(coptime_eval(ScalarType.I64, "(2 + 3) * 4", 1, &result));
    assert(result.bits == 20);
    assert(coptime_eval(ScalarType.I64, "0xf0 | 0x0f & 0x03", 1, &result));
    assert(result.bits == 0xf3);
    assert(coptime_eval(ScalarType.U64, "0xffffffffffffffff + 1", 1, &result));
    assert(result.bits == 0);
    assert(coptime_eval(ScalarType.U8, "(0xf0 & 0x3c) | (0x03 ^ 0x01)", 1, &result));
    assert(result.bits == 0x32);
    assert(coptime_eval(ScalarType.U8, "~0", 1, &result));
    assert(result.bits == 0xff);
    assert(coptime_eval(ScalarType.I8, "-128 >> as<i64>(7)", 1, &result));
    assert(result.bits == 0xff);
    assert(coptime_eval(ScalarType.I8, "-128 >>> as<i64>(7)", 1, &result));
    assert(result.bits == 1);
    assert(coptime_eval(ScalarType.I64, "3 >= 3", 1, &result));
    assert(result.bits == 1);
    assert(coptime_eval(ScalarType.I64, "3 != 4", 1, &result));
    assert(result.bits == 1);
    assert(coptime_eval(ScalarType.U8, "as<u8>(255 > 1)", 1, &result));
    assert(result.bits == 1);
    free_checker();
}

fn void coptime_conversions_sign_extend_and_truncate() @test {
    prepare_checker("coptime SIGNED:i8 = -1\n"
        "coptime EXTENDED:i16 = as<i16>(SIGNED)\n"
        "coptime BIG:i64 = 258\ncoptime TRUNCATED:u8 = as<u8>(BIG)\n");
    Immediate result;
    int extended = value_find("EXTENDED", 0);
    int truncated = value_find("TRUNCATED", 0);
    assert(value_as_immediate(extended, ScalarType.I16, &result));
    assert(result.bits == 0xffff);
    assert(value_as_immediate(truncated, ScalarType.U8, &result));
    assert(result.bits == 2);
    free_checker();
}

fn void expect_coptime_error(String source, int line, String message) {
    expect_layout_error(source, line, "STRUCT", message);
}

fn void coptime_rejects_invalid_literals_and_algebra() @test {
    expect_coptime_error("coptime X:u8 = 256\n", 1,
        "immediate out of u8 range: 256");
    expect_coptime_error("coptime X:u8 = 255 c+ 1\n", 1,
        "coptime arithmetic overflow");
    expect_coptime_error("coptime X:u8 = 0 c- 1\n", 1,
        "coptime arithmetic overflow");
    expect_coptime_error("coptime X:u8 = 16 c* 16\n", 1,
        "coptime arithmetic overflow");
    expect_coptime_error("coptime X:i64 = 9223372036854775807 c+ 1\n", 1,
        "coptime arithmetic overflow");
    expect_coptime_error("coptime X:i8 = -128 % -1\n", 1,
        "invalid coptime division");
    expect_coptime_error("coptime X:i8 = -128 / -1\n", 1,
        "invalid coptime division");
    expect_coptime_error("coptime X:u8 = 1 / 0\n", 1,
        "invalid coptime division");
    expect_coptime_error("coptime X:u8 = 1 << as<i64>(8)\n", 1,
        "invalid coptime shift");
    expect_coptime_error("coptime X:i64 = 1 << as<i64>(-1)\n", 1,
        "invalid coptime shift");
}

fn void coptime_rejects_type_mismatches() @test {
    expect_coptime_error("coptime X:u8 = 1\ncoptime Y:u16 = X\n", 2,
        "coptime type mismatch: want u16, got u8");
    expect_coptime_error("coptime FLAG:u8 = 1 < 2\n", 1,
        "coptime type mismatch: want u8, got i64");
    expect_coptime_error("coptime SHIFT:u8 = 1 << 3\n", 1,
        "coptime type mismatch: want i64, got u8");
    expect_coptime_error("coptime X:u8 = 1\nmov result, X\n", 2,
        "coptime type mismatch: want i64, got u8");
    expect_coptime_error("coptime X:f32 = 1\n", 1,
        "unsupported coptime type f32");
}

fn void coptime_rejects_whitespace_before_type_colon() @test {
    expect_coptime_error("coptime ANSWER :i64 = 41\n", 1,
        "malformed coptime declaration");
    expect_coptime_error("coptime ANSWER\t:i64 = 41\n", 1,
        "malformed coptime declaration");
}

fn void coptime_rejects_nonconstant_and_duplicate_dependencies() @test {
    expect_coptime_error("coptime X:u8 = LATER\ncoptime LATER:u8 = 1\n", 1,
        "unknown coptime value LATER");
    expect_coptime_error("coptime X:u8 = X\n", 1,
        "unknown coptime value X");
    expect_coptime_error("mov runtime, 1\ncoptime X:i64 = runtime\n", 2,
        "coptime runtime reference runtime");
    start_invalid_layout("coptime X:u8 = 1\ncoptime X:u8 = 2\n");
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].line == 2 && lsp_diags[0].rule == "DUP");
    assert(lsp_diags[0].msg == "duplicate value X; original definition at line 1");
    free_checker();
}

fn void coptime_constants_are_rejected_from_runtime_only_operands() @test {
    String[4] sources = {
        "coptime X:i64 = 1\nprint X\n",
        "coptime x:i64 = 1\nprint x\n",
        "coptime X:i64 = 1\nadd result, X, 1\n",
        "coptime X:i64 = 1\nres raw, field, 8\nmed raw_m, raw, field\nstore [raw_m + 0], X\n"
    };
    String[4] messages = {
        "coptime value X is not a runtime value",
        "coptime value x is not a runtime value",
        "coptime value X is not a runtime value",
        "coptime value X is not a runtime value"
    };
    int[4] instruction_counts = { 0, 0, 0, 2 };
    for (int i = 0; i < 4; i++) {
        start_invalid_layout(sources[i]);
        assert(violations == 1 && lsp_diags.len() == 1);
        assert(lsp_diags[0].rule == "STRUCT");
        assert(lsp_diags[0].msg == messages[i]);
        assert(instrs.len() == instruction_counts[i]);
        free_checker();
    }
}

fn void coptime_parser_depth_is_bounded() @test {
    prepare_checker("");
    char[131] source;
    for (int i = 0; i < 65; i++) source[i] = '(';
    source[65] = '1';
    for (int i = 0; i < 65; i++) source[66 + i] = ')';
    Immediate result;
    assert(!coptime_eval(ScalarType.U8, (String)source[..], 1, &result));
    assert(violations == 1 && lsp_diags.len() == 1);
    assert(lsp_diags[0].msg == "coptime expression nesting too deep");
    free_checker();
}

fn void coptime_folds_all_immediate_consumers() @test {
    prepare_checker("coptime SIZE:i64 = 16\ncoptime COUNT:i64 = 2\n"
        "coptime ZERO:i64 = 0\ncoptime LENGTH:i64 = 8\n"
        "coptime OFFSET:i64 = 1\ncoptime X:u8 = 255 + 1\n"
        "coptime ONE:u8 = as<u8>(1 < 2)\n"
        "res raw, field, SIZE\nlayout Entry: value:u8\n"
        "res entries, field, Entry[COUNT]\nmed raw_m, raw, field\n"
        "view raw_v_m, raw_m, ZERO, LENGTH\nmov.u8 base, ONE\n"
        "add.u8 sum, base, X\nload.u8 loaded, [raw_m + OFFSET]\n");
    assert(cells[0].size == 16 && cells[1].size == 2);
    assert(meds[1].extent == 8);
    assert(meds[1].view_offset.operand_kind == OperandKind.IMMEDIATE);
    assert(meds[1].view_length.immediate.bits == 8);
    assert(instrs[4].operand_kind == OperandKind.IMMEDIATE);
    assert(instrs[4].immediate.bits == 1);
    assert(instrs[5].operand_kind == OperandKind.IMMEDIATE);
    assert(instrs[5].immediate.bits == 0);
    assert(instrs[6].b == 1 && instrs[6].c == -1);
    int[NODE_MAX] storage;
    List{int} live;
    live.init_wrapping_array(workmem, storage[..]);
    live.clear();
    prepare_emit_info();
    scan_live_values(0, &live);
    assert(!live.contains(value_find("X", 0)));
    free_checker();
}
