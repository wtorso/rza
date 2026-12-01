module rez3asm;

import std::core::dstring;

const String MIGRATION_REDEFINITIONS =
    "mov %r0, 41\n"
    "inc %r0\n"
    "mov %r1, %r0\n"
    "inc %r0\n"
    "print %r1\n"
    "print %r0\n"
    "cinc %r1\n"
    "print %r1\n"
    "ret\n";

const String MIGRATION_LOOP =
    "mov %r0, 0\n"
    "mov %r1, 0\n"
    "jmp loop\n"
    "loop:\n"
    "add %r0, %r0, %r1\n"
    "inc %r1\n"
    "slt %r2, %r1, 4\n"
    "brnz %r2, loop\n"
    "print %r0\n"
    "ret\n";

const String MIGRATION_BITCASTS =
    "mov.f32 %r0, 0x3f800000\n"
    "bitcast.i32.f32 %r1, %r0\n"
    "print %r1\n"
    "mov.i32 %r0, -2147483648\n"
    "bitcast.f32.i32 %r1, %r0\n"
    "bitcast.u32.f32 %r2, %r1\n"
    "print %r2\n"
    "ret\n";

ulong[NODE_MAX] migration_regs;
ulong[NODE_MAX] migration_edge_values;

fn ulong migration_bits(ulong value, ScalarType type) {
    switch (type) {
        case ScalarType.I8: return (ulong)(long)(ichar)value;
        case ScalarType.U8: return value & 0xff;
        case ScalarType.I16: return (ulong)(long)(short)value;
        case ScalarType.U16: return value & 0xffff;
        case ScalarType.I32: return (ulong)(long)(int)value;
        case ScalarType.U32: case ScalarType.F32: return value & 0xffffffff;
        case ScalarType.I64: case ScalarType.U64: case ScalarType.F64: return value;
        default: unreachable("unexpected migration scalar type");
    }
}

fn ulong migration_alu(AluOp op, ulong left, ulong right, ScalarType type) {
    ulong value;
    switch (op) {
        case AluOp.ADD: case AluOp.CADD: case AluOp.INC:
            value = left + right;
        case AluOp.SUB: case AluOp.CSUB: case AluOp.DEC:
            value = left - right;
        case AluOp.SLT:
            return (long)left < (long)right ? 1 : 0;
        default: unreachable("unexpected migration ALU operation");
    }
    return migration_bits(value, type);
}

fn void migration_data_instr(Instr* ins, ulong[] regs, DString* result) {
    ulong right;
    switch (ins.op) {
        case Op.MOV:
            right = ins.operand_kind == OperandKind.IMMEDIATE ? ins.immediate.bits : regs[ins.b];
            regs[ins.a] = migration_bits(right, ins.scalar_type);
        case Op.ALU1:
            regs[ins.a] = migration_alu(ins.alu_op, regs[ins.a], 1, ins.scalar_type);
        case Op.ALU3:
            right = ins.operand_kind == OperandKind.IMMEDIATE ? ins.immediate.bits : regs[ins.c];
            regs[ins.a] = migration_alu(ins.alu_op, regs[ins.b], right, ins.scalar_type);
        case Op.BITCAST:
            regs[ins.a] = migration_bits(regs[ins.b], ins.scalar_type);
        case Op.PRINT:
            ulong bits = regs[ins.a];
            if (bits <= (ulong)long::max) {
                result.appendf("%d\n", (long)bits);
            } else {
                result.appendf("%d\n", -1 - (long)(ulong::max - bits));
            }
        default: unreachable("unexpected migration data instruction");
    }
}

fn int migration_target_pc(Instr* ins) {
    for (sz i = 0; i < labels.len(); i++) {
        if (labels[i].block != ins.block || labels[i].name != ins.s1) continue;
        for (sz j = 0; j < instrs.len(); j++) {
            if (instrs[j].op == Op.LABEL && instrs[j].line == labels[i].line &&
                    instrs[j].block == labels[i].block) {
                return (int)j;
            }
        }
    }
    unreachable("migration target missing from parsed model");
}

fn int migration_take_edge(Instr* ins, ulong[] regs) {
    BlockEdge edge = block_edges[ins.x];
    if (edge.successor >= 0) {
        Block successor = blocks[edge.successor];
        for (int i = 0; i < edge.arg_count; i++) {
            migration_edge_values[i] = regs[block_edge_args[edge.first_arg + i]];
        }
        for (int i = 0; i < edge.arg_count; i++) {
            int param = block_params[(sz)(successor.first_param + i)].value;
            regs[param] = migration_edge_values[i];
        }
    }
    return migration_target_pc(ins);
}

fn String migration_execute(String source, bool legacy) {
    if (legacy) {
        assert(migration_legacy_parse(source));
    } else {
        reset_state();
        g_lsp_mode = true;
        run_verified(source);
        assert(violations == 0);
    }
    for (int i = 0; i < NODE_MAX; i++) migration_regs[i] = 0;
    DString result = dstring::new(workmem);
    int pc = 0;
    int steps = 0;
    while (pc < (int)instrs.len()) {
        assert(steps++ < 1024);
        Instr* ins = &instrs[pc];
        switch (ins.op) {
            case Op.LABEL: pc++;
            case Op.JMP: pc = migration_take_edge(ins, migration_regs[..]);
            case Op.BRZ: case Op.BRNZ:
                bool zero = migration_regs[ins.a] == 0;
                bool taken = ins.op == Op.BRZ ? zero : !zero;
                pc = taken ? migration_take_edge(ins, migration_regs[..]) : pc + 1;
            case Op.RET: return result.copy_str(workmem);
            default:
                migration_data_instr(ins, migration_regs[..], &result);
                pc++;
        }
    }
    unreachable("migration program did not return");
}

fn String migration_assert_rewrite(String input, String expected) {
    DString rewritten = dstring::new(workmem);
    assert(migration_rewrite_source(input, &rewritten));
    String migrated = rewritten.copy_str(workmem);
    assert(!migrated.contains("%r"));
    String before = migration_execute(input, true);
    String after = migration_execute(migrated, false);
    assert(before == expected);
    assert(after == expected);
    return migrated;
}

fn void migration_rewrites_redefinitions_and_strict_rmw() @test {
    prepare_checker("");
    String migrated = migration_assert_rewrite(MIGRATION_REDEFINITIONS, "42\n43\n43\n");
    assert(migrated.contains("inc _mr0_1, _mr0\n"));
    assert(migrated.contains("mov _mr1, _mr0_1\n"));
    assert(migrated.contains("inc _mr0_2, _mr0_1\n"));
    assert(migrated.contains("cinc _mr1_1, _mr1\n"));
    free_checker();
}

fn void migration_rewrites_a_parameterized_loop() @test {
    prepare_checker("");
    String migrated = migration_assert_rewrite(MIGRATION_LOOP, "6\n");
    assert(migrated.contains("jmp loop(_mr0, _mr1)\n"));
    assert(migrated.contains("loop(_mr0_1, _mr1_1):\n"));
    assert(migrated.contains("add _mr0_2, _mr0_1, _mr1_1\n"));
    assert(migrated.contains("inc _mr1_2, _mr1_1\n"));
    assert(migrated.contains("brnz _mr2, loop(_mr0_2, _mr1_2)\n"));
    assert(migrated.contains("print _mr0_2\n"));
    free_checker();
}

fn void migration_preserves_bitcast_scalar_interpretations() @test {
    prepare_checker("");
    String migrated = migration_assert_rewrite(MIGRATION_BITCASTS,
        "1065353216\n2147483648\n");
    assert(migrated.contains("bitcast.i32.f32 _mr1, _mr0\n"));
    assert(migrated.contains("bitcast.f32.i32 _mr1_1, _mr0_1\n"));
    assert(migrated.contains("bitcast.u32.f32 _mr2, _mr1_1\n"));
    free_checker();
}

fn void migration_rejects_an_unproved_fallthrough_join() @test {
    prepare_checker("");
    DString rewritten = dstring::new(workmem);
    bool ok = migration_rewrite_source(
        "mov %r0, 0\nbrz %r0, join\nmov %r0, 1\njoin:\nprint %r0\nret\n",
        &rewritten);
    assert(!ok);
    assert(rewritten.len() == 0);
    free_checker();
}


fn void migration_preserves_non_value_declaration_lines() @test {
    prepare_checker("");
    DString rewritten = dstring::new(workmem);
    bool ok = migration_rewrite_source(
        "cav main, field\nres number, main, 8\nmed number_m, number, main\n"
        "mov %r0, 42\nprint %r0\ndecay main\nret\n", &rewritten);
    assert(ok);
    String migrated = rewritten.str_view();
    assert(migrated.contains("cav main, field\n"));
    assert(migrated.contains("res number, main, 8\n"));
    assert(migrated.contains("med number_m, number, main\n"));
    assert(migrated.contains("decay main\n"));
    free_checker();
}
