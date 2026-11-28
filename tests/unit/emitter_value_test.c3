module rez3asm;

import std::collections::list;

fn void runtime_values_emit_c_locals_without_register_storage() @test {
    prepare_checker("coptime ANSWER:i64 = 41\nmov %r0, ANSWER\n"
        "mov answer, %r0\nprint answer\n");
    String code = emit();
    assert(value_cname(0) == "v0");
    assert(value_cname(15) == "v15");
    assert(code.contains("int64_t v0 = 0;"));
    assert(code.contains("int64_t v17 = 0;"));
    assert(!code.contains("int64_t v16 = 0;"));
    assert(!code.contains("int64_t r0"));
    assert(!code.contains("regs[16]"));
    free_checker();
}

fn void live_value_scan_covers_operation_specific_operands() @test {
    prepare_checker("coptime ONE:i64 = 1\nres raw, field, 32\nmed raw_m, raw, field\n"
        "mov offset, 0\nmov length, 8\nview slice_m, raw_m, offset, length\n"
        "mov source, ONE\nmov dest, source\ncvt.f64.i64 converted, dest\n"
        "bitcast.i64.f64 bits, converted\nadd sum, bits, ONE\ninc next, sum\n"
        "store [raw_m + offset], next\nload loaded, [raw_m + offset]\n"
        "print loaded\nawait completed\ninc %r0\njmp join(next)\n"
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
    assert(code.contains("int64_t b0 = v19;"));
    assert(code.contains("int64_t b1 = v18;"));
    assert(code.contains("v18 = b0;"));
    assert(code.contains("v19 = b1;"));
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
    assert(caller.contains("int64_t v17 = 0;"));
    assert(caller.contains("int64_t v22 = 0;"));
    assert(!caller.contains("int64_t v18 = 0;"));
    assert(!caller.contains("int64_t v19 = 0;"));
    assert(!caller.contains("int64_t v20 = 0;"));
    assert(!caller.contains("int64_t v21 = 0;"));
    assert(code.contains(
        "typedef struct { RezCellMed meds[1]; int64_t values[1]; } AcState_1;"));
    assert(code.contains("typedef struct { RezCellMed meds[1]; } AcState_2;"));
    assert(code.contains("ac_state_1.values[0] = v17;"));
    assert(code.contains("v17 = ac_state_1.values[0];"));
    assert(!code.contains("ac_state_1.values[1]"));
    assert(!code.contains("int64_t v16 = 0;"));
    assert(code.contains("int64_t v18 = 0;"));
    assert(code.contains("int64_t v19 = 0;"));
    assert(code.contains("int64_t v20 = 0;"));
    assert(code.contains("int64_t v21 = 0;"));
    assert(code.contains("(void)v20;"));
    assert(!code.contains("regs[16]"));
    free_checker();
}
