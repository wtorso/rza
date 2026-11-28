module rez3asm;

import std::collections::list;

fn void immediate_store_and_left_alu_emit_constant_operands() @test {
    prepare_checker("res raw, field, 8\nmed raw_m, raw, field\n"
        "store [raw_m + 0], 0\nadd.f32 result, 0x3f800000, 0x40000000\nret\n");
    String code = emit();
    assert(code.contains("memcpy((char*)p + 0, &0LL, 8);"));
    assert(code.contains("rez_f32_add(rez_f32_from_bits(0x3f800000ULL), "
        "rez_f32_from_bits(0x40000000ULL))"));
    free_checker();
}

fn void runtime_values_emit_c_locals_without_register_storage() @test {
    prepare_checker("coptime ANSWER:i64 = 41\nmov answer, ANSWER\nprint answer\n");
    String code = emit();
    ValueId answer = value_find("answer", 0);
    assert(answer == 1 && value_cname(answer) == "v1");
    assert(code.contains("int64_t v1 = 0;"));
    assert(!code.contains("int64_t v0 = 0;"));
    assert(!code.contains("int64_t r0"));
    assert(!code.contains("regs[16]"));
    free_checker();
}

fn void live_value_scan_covers_operation_specific_operands() @test {
    prepare_checker("mov marker, 0\ncoptime ONE:i64 = 1\n"
        "res raw, field, 32\nmed raw_m, raw, field\n"
        "mov offset, 0\nmov length, 8\nview slice_m, raw_m, offset, length\n"
        "mov source, ONE\nmov dest, source\ncvt.f64.i64 converted, dest\n"
        "bitcast.i64.f64 bits, converted\nadd sum, bits, ONE\ninc next, sum\n"
        "store [raw_m + offset], next\nload loaded, [raw_m + offset]\n"
        "print loaded\nawait completed\njmp join(next)\n"
        "join(param):\nbrz param, join(param)\nret\n");
    int[NODE_MAX] storage;
    List{int} live;
    live.init_wrapping_array(workmem, storage[..]);
    live.clear();
    scan_live_values(0, &live);
    assert(live.len() == 12);
    assert(live.contains(0));
    assert(!live.contains(value_find("ONE", 0)));
    String[] names = {
        "offset", "length", "source", "dest", "converted", "bits",
        "sum", "next", "loaded", "completed", "param"
    };
    foreach (name : names) assert(live.contains(value_find(name, 0)));
    free_checker();
}

fn void block_arguments_emit_parallel_copies() @test {
    prepare_checker("mov left, 1\nmov right, 2\njmp loop(left, right)\n"
        "loop(a, b):\nbrnz a, loop(b, a)\nret\n");
    String code = emit();
    assert(code.contains("int64_t b0 = v3;"));
    assert(code.contains("int64_t b1 = v2;"));
    assert(code.contains("v2 = b0;"));
    assert(code.contains("v3 = b1;"));
    free_checker();
}

fn void async_capture_is_bounded_to_outer_runtime_reads() @test {
    prepare_checker("res x, field, 8\nmed x_m, x, field\ncoptime ONE:i64 = 1\n"
        "mov outer, 40\nacasc captured: x_m -> first_out\n"
        "load local, [x_m + 0]\nadd result, local, ONE\n"
        "store [x_m + 0], result\nprint outer\nendc\n"
        "med first_out_m, first_out, field\n"
        "acasc uncaptured: first_out_m -> second_out\n"
        "mov discarded, ONE\nload fresh, [first_out_m + 0]\n"
        "store [first_out_m + 0], fresh\nendc\nawait finished\nret\n");
    String code = emit();
    sz caller_start = code.index_of("static bool rez3asm_main(void) {") ?? unreachable();
    String caller_with_end = code[caller_start..];
    sz caller_end = caller_with_end.index_of("\nint main(void) {") ?? unreachable();
    String caller = caller_with_end[..caller_end];
    assert(caller.contains("int64_t v1 = 0;"));
    assert(caller.contains("int64_t v6 = 0;"));
    assert(!caller.contains("int64_t v2 = 0;"));
    assert(!caller.contains("int64_t v3 = 0;"));
    assert(!caller.contains("int64_t v4 = 0;"));
    assert(!caller.contains("int64_t v5 = 0;"));
    assert(code.contains(
        "typedef struct { RezCellMed meds[1]; int64_t values[1]; } AcState_1;"));
    assert(code.contains("typedef struct { RezCellMed meds[1]; } AcState_2;"));
    assert(code.contains("ac_state_1.values[0] = v1;"));
    assert(code.contains("v1 = ac_state_1.values[0];"));
    assert(!code.contains("ac_state_1.values[1]"));
    assert(!code.contains("int64_t v0 = 0;"));
    assert(code.contains("int64_t v2 = 0;"));
    assert(code.contains("int64_t v3 = 0;"));
    assert(code.contains("int64_t v4 = 0;"));
    assert(code.contains("int64_t v5 = 0;"));
    assert(code.contains("(void)v4;"));
    assert(!code.contains("regs[16]"));
    free_checker();
}
