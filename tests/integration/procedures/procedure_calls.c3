module rza_tests;

import std::io;
import std::io::path;

const String VALUE_GLOBALS = "res input, field, 8\nmed input_m, input, field\n";
const String CALL_PREFIX = "proc add(a, b):\n    add sum, a, b\n    ret sum\nmov x, 1\n";
const String VALUE_ARTIFACT_SOURCE = "proc legacy:\n    ret\n"
    "proc add(a, b):\n    add sum, a, b\n    ret sum\n"
    "mov x, 40\nmov y, 2\ncall answer, add(x, y)\n"
    "call add(x, y)\ncall legacy\nret\n";
const String VALUE_EPILOGUE_SOURCE = "res raw, field, 8\nmed raw_m, raw, field\n"
    "proc legacy:\n    cav legacy_scratch, legacy\n    ret\n"
    "proc add(a, b):\n    cav add_scratch, add\n    add sum, a, b\n    ret sum\n"
    "mov x, 40\nmov y, 2\nacasc work: raw_m -> out\n    print x\nendc\n"
    "med out_m, out, field\ncall answer, add(x, y)\nprint answer\n"
    "acasc again: raw_m -> again_out\n    print x\nendc\n"
    "med again_out_m, again_out, field\ncall add(x, y)\ncall legacy\n"
    "probe out_m\nprobe again_out_m\nret\n";
const String ASYNC_ABORT_SOURCE = "res raw, field, 8\nmed raw_m, raw, field\n"
    "acasc bump: raw_m -> out\n        mov one, 1\n"
    "    store [raw_m + 0], one\n    print one\nendc\nmed out_m, out, field\n"
    "proc outcome(out_m:ro):\n    acasc blocked: out_m -> blocked_out\n"
    "        load blocked, [out_m + 0]\n    endc\n    mov result, 42\n    ret result\n"
    "call answer, outcome()\nprint answer\nawait empty\nprint empty\nret\n";
const String CRC_VALUE_SOURCE = "proc crc_value(a, b):\n    crc32c checksum, a, b\n"
    "    xor result, checksum, 0xffffffff\n    ret result\n"
    "proc crc_fault(a, b):\n    crc32c checksum, a, b\n"
    "    mov maximum, 9223372036854775807\n    cadd overflow, maximum, 1\n"
    "    ret checksum\nret\n";
const String CRC_VALUE_HOST = "\nstatic RzaContext ctx;\n"
    "bool crc_value_test_hardware(RzaContext *ctx);\n"
    "void crc_value_test_force(RzaContext *ctx, int hardware);\n"
    "static int exercise_crc_value(void) {\n"
    "    int64_t word = INT64_C(0x3837363534333231);\n"
    "    int64_t result = INT64_C(0x0123456789abcdef);\n"
    "    RzaResult status = rza_crc_value(&ctx, INT64_C(0xffffffff), word, &result);\n"
    "    if (status.code != RZA_OK || result != INT64_C(1619493018)) return 1;\n"
    "    status = rza_crc_value(&ctx, INT64_C(0xffffffff), word, NULL);\n"
    "    if (status.code != RZA_OK) return 2;\n"
    "    result = INT64_C(0x0123456789abcdef);\n"
    "    status = rza_crc_fault(&ctx, INT64_C(0xffffffff), word, &result);\n"
    "    if (status.code != RZA_FAULT_ARITHMETIC_OVERFLOW || status.line != 8) return 3;\n"
    "    if (result != INT64_C(0x0123456789abcdef)) return 4;\n"
    "    status = rza_crc_fault(&ctx, INT64_C(0xffffffff), word, NULL);\n"
    "    if (status.code != RZA_FAULT_ARITHMETIC_OVERFLOW || status.line != 8) return 5;\n"
    "    return 0;\n}\n\nint main(void) {\n"
    "    rza_context_init(&ctx);\n"
    "    if (rza_boot(&ctx).code != RZA_OK) return 10;\n"
    "    bool hardware = crc_value_test_hardware(&ctx);\n"
    "#if REZ_CRC32C_X86\n    crc_value_test_force(&ctx, 0);\n#endif\n"
    "    int status = exercise_crc_value();\n    if (status != 0) return 20 + status;\n"
    "#if REZ_CRC32C_X86\n    if (hardware) {\n"
    "        crc_value_test_force(&ctx, 1);\n"
    "        status = exercise_crc_value();\n"
    "        if (status != 0) return 40 + status;\n    }\n#endif\n"
    "    printf(\"CRC32C_VALUE_OK hardware=%d\\n\", hardware ? 1 : 0);\n"
    "    return 0;\n}\n";

const String DIRECT_ARTIFACT_SOURCE = "res raw, field, 16\nmed raw_m, raw, field\n"
    "proc mixed(med first_m:rw, value, med middle_m:ro, other, med last_m:rw):\n"
    "    crc32c result, value, other\n    ret result\nmov x, 1\nmov y, 2\n"
    "call answer, mixed(raw_m, x, raw_m, y, raw_m)\n"
    "call mixed(raw_m, x, raw_m, y, raw_m)\nret\n";
const String FRAME_FREE_ABI_SOURCE = "res raw, field, 8\nmed raw_m, raw, field\n"
    "proc free_shape(med first_m:ro, left, med middle_m:ro, right, med last_m:ro):\n"
    "    add sum, left, right\n    ret sum\nmov x, 40\nmov y, 2\n"
    "call answer, free_shape(raw_m, x, raw_m, y, raw_m)\nprint answer\n"
    "call free_shape(raw_m, x, raw_m, y, raw_m)\nret\n";
const String FRAME_OWNING_ABI_SOURCE = "res raw, field, 8\nmed raw_m, raw, field\n"
    "proc normal(med first_m:ro, left, med middle_m:ro, right, med last_m:ro):\n"
    "    cav scratch, normal\n    add sum, left, right\n    ret sum\n"
    "mov x, 40\nmov y, 2\ncall answer, normal(raw_m, x, raw_m, y, raw_m)\n"
    "print answer\ncall normal(raw_m, x, raw_m, y, raw_m)\nret\n";
const String CRC_ABI_SOURCE =
    "proc crc_shape(med first_m:ro, left, med middle_m:ro, right, med last_m:ro):\n"
    "    crc32c checksum, left, right\n    xor result, checksum, 0xffffffff\n"
    "    ret result\nret\n";
const String CRC_ABI_HOST = "static_assert(sizeof(RezCellMed) == 56);\n"
    "static int exercise_crc_abi(RzaContext *ctx) {\n"
    "    RezCellMed med = {0};\n"
    "    int64_t word = INT64_C(0x3837363534333231);\n"
    "    int64_t result = 0;\n"
    "    if (!p_crc_shape(ctx, med, INT64_C(0xffffffff), med, word, med,\n"
    "            &result)) return 1;\n"
    "    if (result != INT64_C(1619493018)) return 2;\n"
    "    if (!p_crc_shape(ctx, med, INT64_C(0xffffffff), med, word, med,\n"
    "            NULL)) return 3;\n"
    "    return 0;\n}\n\nint main(void) {\n"
    "    static RzaContext ctx;\n    rza_context_init(&ctx);\n"
    "    if (!rez3asm_main(&ctx)) return 10;\n"
    "    bool hardware = rez_crc32c_hardware(&ctx.g_runtime);\n"
    "#if REZ_CRC32C_X86\n    ctx.g_runtime.crc32c_hw = 0;\n#endif\n"
    "    int status = exercise_crc_abi(&ctx);\n"
    "    if (status != 0) return 20 + status;\n"
    "#if REZ_CRC32C_X86\n    if (hardware) {\n        ctx.g_runtime.crc32c_hw = 1;\n"
    "        status = exercise_crc_abi(&ctx);\n"
    "        if (status != 0) return 40 + status;\n    }\n#endif\n"
    "    printf(\"MEDIATOR_ABI_CRC_OK hardware=%d\\n\", hardware ? 1 : 0);\n"
    "    return 0;\n}\n";
const String ORDERED_ALIAS_SOURCE = "layout Entry: value:i64\n"
    "res entries, field, Entry[2]\nmed entries_m, entries, field\n"
    "proc pair(med left_m:rw:Entry, med right_m:rw:Entry):\n"
    "    mov one, 1\n    store [left_m + 0].value, one\n"
    "    mov two, 2\n    store [right_m + 0].value, two\n"
    "    load first, [left_m + 0].value\n    mov three, 3\n"
    "    store [left_m + 0].value, three\n    load second, [right_m + 0].value\n"
    "    add result, first, second\n    ret result\n"
    "proc symbolic(med input_m:rw:Entry):\n    cav scratch, symbolic\n"
    "    view window_m, input_m, 0, 1\n    mov value, 73\n"
    "    store [window_m + 0].value, value\n    load result, [window_m + 0].value\n"
    "    ret result\ncall answer, pair(entries_m, entries_m)\nprint answer\n"
    "load final, [entries_m + 0].value\nprint final\n"
    "call viewed, symbolic(entries_m)\nprint viewed\n"
    "load preserved, [entries_m + 0].value\nprint preserved\nret\n";
const String DEAD_FORMAL_SOURCE = "cav temporary, field\nres dead, temporary, 8\n"
    "med dead_m, dead, temporary\nproc unused(med input_m:ro):\n"
    "    mov result, 42\n    ret result\nproc inspect(med input_m:ro):\n"
    "    probe input_m\n    ret\ndecay temporary\ncall answer, unused(dead_m)\n"
    "print answer\ncall inspect(dead_m)\nret\n";
const String SHORT_ACCESS_SOURCE = "res storage, field, 4\nmed storage_m, storage, field\n"
    "proc read(med input_m:ro):\n    load result, [input_m + 0]\n"
    "    print result\n    ret result\ncall answer, read(storage_m)\n"
    "print answer\nret\n";
const String EMPTY_ACCESS_SOURCE = "res storage, field, 8\nmed storage_m, storage, field\n"
    "view empty_m, storage_m, 0, 0\nproc read(med input_m:ro):\n"
    "    load result, [input_m + 0]\n    print result\n    ret result\n"
    "call answer, read(empty_m)\nprint answer\nret\n";
const String SHORT_VIEW_SOURCE = "layout Entry: value:i64\nres entries, field, Entry[1]\n"
    "med entries_m, entries, field\nproc make_view(med input_m:rw:Entry):\n"
    "    view window_m, input_m, 0, 2\n    ret\ncall make_view(entries_m)\nret\n";
const String EMPTY_VIEW_SOURCE = "layout Entry: value:i64\nres entries, field, Entry[1]\n"
    "med entries_m, entries, field\nview empty_m, entries_m, 0, 0\n"
    "proc make_view(med input_m:rw:Entry):\n    view window_m, input_m, 0, 1\n"
    "    ret\ncall make_view(empty_m)\nret\n";
const String DEAD_BOUNDS_SOURCE = "cav temporary, field\nres storage, temporary, 8\n"
    "med storage_m, storage, temporary\nview empty_dead_m, storage_m, 0, 0\n"
    "proc read(med input_m:ro):\n    load result, [input_m + 0]\n"
    "    ret result\ndecay temporary\ncall answer, read(empty_dead_m)\n"
    "print answer\nret\n";
const String PARTIAL_WRITE_SOURCE = "res caller, field, 8\nmed caller_m, caller, field\n"
    "res empty_storage, field, 8\nmed empty_storage_m, empty_storage, field\n"
    "view empty_m, empty_storage_m, 0, 0\ncav temporary, field\n"
    "res dead, temporary, 8\nmed dead_m, dead, temporary\n"
    "proc fail(med output_m:rw, med first_m:rw, med second_m:rw):\n"
    "    mov visible, 91\n    store [output_m + 0], visible\n"
    "    load written, [output_m + 0]\n    print written\n"
    "    store [first_m + 0], visible\n    store [second_m + 0], visible\n"
    "    ret visible\ndecay temporary\n"
    "call answer, fail(caller_m, empty_m, dead_m)\nprint answer\nret\n";
const String SYNC_DEAD_ENTRY_SOURCE = "res caller, field, 8\n"
    "med caller_m, caller, field\ncav temporary, field\n"
    "res dead, temporary, 8\nmed dead_m, dead, temporary\n"
    "proc generic(med output_m:rw, med input_m:rw):\n"
    "    mov visible, 91\n    store [output_m + 0], visible\n    print visible\n"
    "    casc blocked: output_m,input_m -> blocked_out[field]\n"
    "        mov hidden, 7\n        store [output_m + 0], hidden\n"
    "        print hidden\n    endc\n    ret\ndecay temporary\n"
    "call generic(caller_m, dead_m)\nmed blocked_out_m, blocked_out, field\n"
    "probe blocked_out_m\nload preserved, [caller_m + 0]\nprint preserved\nret\n";
const String SYNC_FIRST_DEAD_SOURCE = "cav first_frame, field\n"
    "res first, first_frame, 8\nmed first_actual_m, first, first_frame\n"
    "cav second_frame, field\nres second, second_frame, 8\n"
    "med second_actual_m, second, second_frame\n"
    "proc ordered(med first_m:rw, med second_m:rw):\n"
    "    casc ordered: first_m,second_m -> ordered_out[field]\n"
    "        mov hidden, 1\n        print hidden\n    endc\n    ret\n"
    "decay first_frame\ndecay second_frame\n"
    "call ordered(first_actual_m, second_actual_m)\nret\n";
const String SYNC_ALIAS_SOURCE = "res aliased, field, 8\nmed aliased_m, aliased, field\n"
    "proc pair(med left_m:rw, med right_m:rw):\n"
    "    casc alias: left_m,right_m -> alias_out[field]\n"
    "        mov one, 1\n        store [left_m + 0], one\n"
    "        mov two, 2\n        store [right_m + 0], two\n"
    "        load first, [left_m + 0]\n        mov three, 3\n"
    "        store [left_m + 0], three\n        load second, [right_m + 0]\n"
    "        add result, first, second\n        print result\n    endc\n    ret\n"
    "call pair(aliased_m, aliased_m)\nload final, [aliased_m + 0]\nprint final\n"
    "med alias_out_m, alias_out, field\nprobe alias_out_m\nret\n";

const String ASYNC_FORWARD_SOURCE = "res input, field, 8\nmed root_m, input, field\n"
    "proc leaf(med left_m:ro, med right_m:ro):\n"
    "    acasc capture: left_m,right_m -> capture_out\n"
    "        load left, [left_m + 0]\n        load right, [right_m + 0]\n"
    "        add total, left, right\n        print total\n    endc\n    ret\n"
    "proc middle(med input_m:ro):\n    call leaf(input_m, input_m)\n    ret\n"
    "proc outer(med input_m:ro):\n    call middle(input_m)\n    ret\n"
    "mov seven, 7\nstore [root_m + 0], seven\ncall outer(root_m)\n"
    "med capture_out_m, capture_out, field\nprobe capture_out_m\n"
    "await empty\nprint empty\nret\n";
const String ASYNC_VIEW_SOURCE = "res input, field, 16\nmed input_m, input, field\n"
    "proc capture(med source_m:ro):\n    view window_m, source_m, 8, 8\n"
    "    acasc view_capture: window_m -> view_out\n"
    "        load value, [window_m + 0]\n        print value\n    endc\n    ret\n"
    "mov low, 11\nstore [input_m + 0], low\nmov high, 73\n"
    "store [input_m + 8], high\ncall capture(input_m)\n"
    "med view_out_m, view_out, field\nprobe view_out_m\nret\n";
const String ASYNC_ENQUEUE_DEAD_SOURCE = "res raw, field, 8\nmed raw_m, raw, field\n"
    "acasc bump: raw_m -> out\n    mov one, 1\n    print one\nendc\n"
    "med out_m, out, field\nproc outcome(med input_m:ro):\n"
    "    acasc blocked: input_m -> blocked_out\n"
    "        load blocked, [input_m + 0]\n    endc\n    mov result, 42\n"
    "    ret result\ncall answer, outcome(out_m)\nprint answer\n"
    "med blocked_out_m, blocked_out, field\nawait empty\nprint empty\n"
    "probe blocked_out_m\nret\n";
const String ASYNC_STALE_SOURCE = "res state, field, 8\nmed state_m, state, field\n"
    "proc produce(med source_m:ro):\n    acasc produce: source_m -> produced\n"
    "        load value, [source_m + 0]\n    endc\n    ret\n"
    "proc observe(med saved_m:ro, med root_m:ro):\n    view saved_view_m, saved_m, 0, 8\n"
    "    call produce(root_m)\n    await nested_pending\n"
    "    probe saved_m\n    probe saved_view_m\n    ret\n"
    "mov seven, 7\nstore [state_m + 0], seven\ncall produce(state_m)\n"
    "med produced_m, produced, field\nawait initial_pending\n"
    "call observe(produced_m, state_m)\nprobe produced_m\nret\n";
const String ASYNC_NON_FIELD_SOURCE = "cav temporary, field\n"
    "res local, temporary, 8\nmed local_m, local, temporary\n"
    "proc leaf(med input_m:ro):\n    acasc capture: input_m -> capture_out\n"
    "        load value, [input_m + 0]\n    endc\n    ret\n"
    "proc middle(med input_m:ro):\n    call leaf(input_m)\n    ret\n"
    "proc outer(med input_m:ro):\n    call middle(input_m)\n    ret\n"
    "call outer(local_m)\nret\n";

const String DIRECT_RING_SOURCE = "layout Ring: read_pos:i64, count:i64\n"
    "layout Slot: value:i64\nres ring_a, field, Ring\nres slots_a, field, Slot[2]\n"
    "res ring_b, field, Ring\nres slots_b, field, Slot[2]\n"
    "med ring_a_m, ring_a, field\nmed slots_a_m, slots_a, field\n"
    "med ring_b_m, ring_b, field\nmed slots_b_m, slots_b, field\n"
    "proc ring_push(med ring_m:rw:Ring, input, med slots_m:rw:Slot):\n"
    "    cav push_scratch, ring_push\n    load count, [ring_m + 0].count\n"
    "    mov capacity, 2\n    sub remaining, capacity, count\n"
    "    brz remaining, push_full\n    load read_pos, [ring_m + 0].read_pos\n"
    "    add write_pos, read_pos, count\n    mod write_index, write_pos, capacity\n"
    "    store [slots_m + write_index].value, input\n    inc next_count, count\n"
    "    store [ring_m + 0].count, next_count\n    jmp push_done(next_count)\n"
    "push_full:\n    mov rejected, -1\n    jmp push_done(rejected)\n"
    "push_done(accepted):\n    ret accepted\n"
    "proc ring_pop(ignored, med ring_m:rw:Ring, med slots_m:rw:Slot):\n"
    "    cav pop_scratch, ring_pop\n    load count, [ring_m + 0].count\n"
    "    brz count, pop_empty\n    load read_pos, [ring_m + 0].read_pos\n"
    "    load output, [slots_m + read_pos].value\n    inc next_pos, read_pos\n"
    "    mov capacity, 2\n    mod wrapped_pos, next_pos, capacity\n"
    "    store [ring_m + 0].read_pos, wrapped_pos\n    dec next_count, count\n"
    "    store [ring_m + 0].count, next_count\n    jmp pop_done(output)\n"
    "pop_empty:\n    mov rejected, -1\n    jmp pop_done(rejected)\n"
    "pop_done(answer):\n    ret answer\n"
    "proc ring_peek(first, med ring_m:ro:Ring, second, med slots_m:ro:Slot):\n"
    "    load read_pos, [ring_m + 0].read_pos\n"
    "    load value, [slots_m + read_pos].value\n    add subtotal, first, value\n"
    "    add result, subtotal, second\n    ret result\n"
    "mov ten, 10\nmov twenty, 20\nmov thirty, 30\nmov seventy, 70\n"
    "mov zero, 0\nmov hundred, 100\nmov one, 1\n"
    "call ring_push(ring_a_m, ten, slots_a_m)\n"
    "call a_filled, ring_push(ring_a_m, twenty, slots_a_m)\nprint a_filled\n"
    "call b_filled, ring_push(ring_b_m, seventy, slots_b_m)\nprint b_filled\n"
    "call a_first, ring_pop(zero, ring_a_m, slots_a_m)\nprint a_first\n"
    "call peeked, ring_peek(hundred, ring_a_m, one, slots_a_m)\nprint peeked\n"
    "call ring_push(ring_a_m, thirty, slots_a_m)\n"
    "call a_second, ring_pop(zero, ring_a_m, slots_a_m)\nprint a_second\n"
    "call a_third, ring_pop(zero, ring_a_m, slots_a_m)\nprint a_third\n"
    "call b_only, ring_pop(zero, ring_b_m, slots_b_m)\nprint b_only\n"
    "call a_empty, ring_pop(zero, ring_a_m, slots_a_m)\nprint a_empty\n"
    "load a_count, [ring_a_m + 0].count\nprint a_count\n"
    "load b_count, [ring_b_m + 0].count\nprint b_count\nret\n";

fn int? check_source(String name, String source, int status, String expected_out,
        String expected_err) {
    String path = temp_path(name);
    write_file(path, source)!;
    String generated = temp_path("value-call.c");
    String executable = temp_path("value-call.exe");
    ProcessResult emitted = run_simple({compiler_path(), path, "--emit-c", "-o", generated})!;
    if (!expect(emitted.status == 0 && emitted.stdout_text.len == 0 &&
            emitted.stderr_text.len == 0, "value call emission")) {
        print_result(emitted);
        return 1;
    }
    ProcessResult compiled = compile_c(generated, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "value call compilation with zero warnings")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_program({executable})!;
    bool valid = runtime.status == status && normalize_lines(runtime.stdout_text) == expected_out &&
        normalize_lines(runtime.stderr_text) == expected_err;
    if (!expect(valid, "value call runtime and exact output")) {
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? check_valid_source(String name, String source, String expected) {
    return check_source(name, source, 0, expected, "");
}

fn int? check_validation_only_source(String name, String source) {
    String path = temp_path(name);
    write_file(path, source)!;
    ProcessResult result = run_simple({compiler_path(), path})!;
    bool valid = result.status == 0 && result.stdout_text.len == 0 && result.stderr_text.len == 0;
    if (!expect(valid, name)) {
        print_result(result);
        return 1;
    }
    return 0;
}

fn int? check_mediator_actual_validation() {
    String source = "layout Entry: value:i64\nres raw, field, 8\nres entries, field, Entry[2]\n"
        "med raw_m, raw, field\nmed entries_m, entries, field\n"
        "proc leaf(value, med input_m:rw:Entry):\n    ret\n"
        "proc middle(med input_m:rw:Entry, value):\n    call leaf(value, input_m)\n"
        "    ret\nmov value, 7\ncall leaf(value, entries_m)\n"
        "call middle(entries_m, value)\ncall middle(entries_m, value)\nret\n";
    return check_validation_only_source("mediator-actuals.rza", source);
}

fn int? check_mediator_symbolic_extent_validation() {
    String source = "layout Entry: value:i64\nres entries, field, Entry[1]\n"
        "med entries_m, entries, field\nview empty_m, entries_m, 0, 0\n"
        "view short_m, entries_m, 0, 1\nproc generic(med input_m:rw:Entry):\n"
        "    load value, [input_m + 4].value\n"
        "    view slice_m, input_m, 4, 1\n    store [slice_m + 0].value, value\n"
        "    ret\ncall generic(empty_m)\ncall generic(short_m)\nret\n";
    return check_validation_only_source("mediator-symbolic-extents.rza", source);
}

fn int? check_invalid_source(String name, String source, String expected) {
    String path = temp_path(name);
    write_file(path, source)!;
    String generated = temp_path("invalid-value-call.c");
    ProcessResult result = run_simple({compiler_path(), path, "--emit-c", "-o", generated})!;
    bool valid = result.status == 1 && result.stdout_text.len == 0 &&
        normalize_lines(result.stderr_text) == expected;
    if (!expect(valid, name)) {
        print_result(result);
        return 1;
    }
    return 0;
}

fn int? expect_invalid(String name, String source, int line, String rule, String message) {
    String expected = string::tformat("VIOLATION line %d [%s]: %s", line, rule, message);
    return check_invalid_source(name, source, expected);
}

fn int? invalid_header(String name, String header, String rule, String message) {
    DString source = dstring::temp(VALUE_GLOBALS);
    source.append(header);
    source.append("\n    ret\nret\n");
    return expect_invalid(name, source.str_view(), 3, rule, message);
}

fn int? invalid_call(String name, String call, String message) {
    DString source = dstring::temp(CALL_PREFIX);
    source.append(call);
    source.append("\nret\n");
    return expect_invalid(name, source.str_view(), 5, "STRUCT", message);
}

fn int? check_header_matrix() {
    String source = "res input, field, 8\nmed input_m, input, field\n"
        "proc bare:\n    ret\nproc empty():\n    ret\n"
        "proc unary(a):\n    ret a\nproc unary_empty(a)():\n    ret a\n"
        "proc contracted(a)(input_m:ro):\n    load base, [input_m + 0]\n"
        "    add result, base, a\n    ret result\n"
        "proc legacy(input_m:ro):\n    load base, [input_m + 0]\n    ret\n"
        "mov x, 40\nstore [input_m + 0], x\ncall bare\ncall empty()\n"
        "call one, unary(x)\nprint one\ncall two, unary_empty(x)\nprint two\n"
        "call three, contracted(x)\nprint three\ncall legacy\nret\n";
    return check_valid_source("header-matrix.rza", source, "40\n40\n80");
}

fn int? check_nested_and_zero() {
    String source = "proc add(a, b):\n    add sum, a, b\n    ret sum\n"
        "proc twice(a):\n    call first, add(a, a)\n"
        "    call second, add(first, a)\n    ret second\n"
        "proc answer():\n    mov result, 42\n    ret result\n"
        "mov five, 5\ncall total, twice(five)\nprint total\n"
        "call got, answer\nprint got\ncall answer()\ncall add(five, five)\nret\n";
    return check_valid_source("nested-zero.rza", source, "15\n42");
}

fn int? check_value_async_abort() {
    return check_source("value-async-abort.rza", ASYNC_ABORT_SOURCE, 0, "42\n1\n1",
        "ABORT line 10: cascade blocked: dead mediator out_m");
}

fn int? check_value_discard() {
    return check_valid_source("value-discard.rza", VALUE_EPILOGUE_SOURCE,
        "42\nDEAD\nDEAD\n40\n40");
}

fn int? check_crc_value_runtime() {
    String path = temp_path("crc-value.rza");
    write_file(path, CRC_VALUE_SOURCE)!;
    String generated = temp_path("crc-value-lib.c");
    DString code = dstring::temp(emit_lib_artifact(path, generated)!);
    code.append_string("\nbool crc_value_test_hardware(RzaContext *ctx) {\n"
        "    return rez_crc32c_hardware(&ctx->g_runtime);\n}\n"
        "void crc_value_test_force(RzaContext *ctx, int hardware) {\n"
        "    ctx->g_runtime.crc32c_hw = hardware;\n}\n");
    write_file(generated, code.str_view())!;
    DString host = dstring::temp("#include <stdio.h>\n");
    host.append_string(CRC_VALUE_HOST);
    String host_path = temp_path("crc-value-host.c");
    write_library_host(host_path, artifact_header_path(generated), host.str_view())!;
    String executable = temp_path("crc-value-driver.exe");
    ProcessResult compiled = compile_c_sources({ generated, host_path }, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "CRC value driver compilation with zero warnings")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({executable})!;
    String output = normalize_lines(runtime.stdout_text);
    bool valid_output = output == "CRC32C_VALUE_OK hardware=0" ||
        output == "CRC32C_VALUE_OK hardware=1";
    if (!expect(runtime.status == 0 && runtime.stderr_text.len == 0 && valid_output,
            "CRC portable/hardware value execution and fault publication")) {
        print_result(runtime);
        return 1;
    }
    io::printn(output);
    return 0;
}

fn String? parameter_program() {
    DString source = dstring::temp("proc endpoints(");
    for (int i = 0; i < 64; i++) source.appendf("%sp%d", i == 0 ? "" : ", ", i);
    source.append("):\n    add result, p0, p63\n    ret result\n");
    source.append("mov left, 2\nmov right, 40\ncall answer, endpoints(");
    for (int i = 0; i < 64; i++) {
        String actual = i == 63 ? "right" : "left";
        source.appendf("%s%s", i == 0 ? "" : ", ", actual);
    }
    source.append(")\nprint answer\nret\n");
    return source.str_view();
}

fn String? parameter_overflow() {
    DString source = dstring::temp("proc bad(");
    for (int i = 0; i < 65; i++) source.appendf("%sp%d", i == 0 ? "" : ", ", i);
    source.append("):\n    ret\nret\n");
    return source.str_view();
}

fn int? check_parameter_boundary() {
    if (check_valid_source("parameters-64.rza", parameter_program()!, "42")! != 0) return 1;
    return expect_invalid("parameters-65.rza", parameter_overflow()!, 1, "STRUCT",
        "procedure parameter capacity exceeded");
}

fn int? check_header_diagnostics() {
    if (invalid_header("mixed.rza", "proc bad(a, input_m:ro):", "STRUCT",
            "mixed value parameters and global contract entries")! != 0) return 1;
    if (invalid_header("mixed-reverse.rza", "proc bad(input_m:ro, a):", "STRUCT",
            "mixed value parameters and global contract entries")! != 0) return 1;
    if (invalid_header("suffix-empty.rza", "proc bad()(input_m:ro):", "STRUCT",
            "global contract suffix requires value parameters")! != 0) return 1;
    if (invalid_header("suffix-contract.rza", "proc bad(input_m:ro)(input_m:ro):", "STRUCT",
            "global contract suffix requires value parameters")! != 0) return 1;
    if (invalid_header("duplicate-formal.rza", "proc bad(a, a):", "DUP",
            "duplicate value a; original definition at line 3")! != 0) return 1;
    if (invalid_header("trailing-formal.rza", "proc bad(a,):", "STRUCT",
            "malformed value parameter")! != 0) return 1;
    if (invalid_header("leading-formal.rza", "proc bad(, a):", "STRUCT",
            "malformed value parameter")! != 0) return 1;
    return invalid_header("double-formal.rza", "proc bad(a,, b):", "STRUCT",
        "malformed value parameter");
}

fn int? check_call_diagnostics() {
    if (invalid_call("arity-few.rza", "call add(x)",
            "call add: got 1 arguments, want 2")! != 0) return 1;
    if (invalid_call("arity-many.rza", "call add(x, x, x)",
            "call add: got 3 arguments, want 2")! != 0) return 1;
    if (invalid_call("unknown-actual.rza", "call add(x, y)",
            "unknown value y")! != 0) return 1;
    if (invalid_call("immediate-actual.rza", "call add(x, 1)", "bad name 1")! != 0) return 1;
    DString duplicate = dstring::temp(CALL_PREFIX);
    duplicate.append("call x, add(x, x)\nret\n");
    if (expect_invalid("duplicate-result.rza", duplicate.str_view(), 5, "DUP",
            "duplicate value x; original definition at line 4")! != 0) return 1;
    String void_source = "proc empty():\n    ret\ncall result, empty()\nret\n";
    if (expect_invalid("void-result.rza", void_source, 3, "STRUCT",
            "procedure empty has no value result")! != 0) return 1;
    String comptime_source = "comptime X:i64 = 1\nproc add(a, b):\n"
        "    add sum, a, b\n    ret sum\nmov x, 1\ncall add(x, X)\nret\n";
    return expect_invalid("comptime-actual.rza", comptime_source, 6, "STRUCT",
        "comptime value X is not a runtime value");
}

fn int? check_mediator_actual_diagnostics() {
    if (expect_invalid("mediator-as-value.rza", "res raw, field, 8\nmed raw_m, raw, field\n"
            "proc id(value):\n    ret value\ncall id(raw_m)\nret\n", 5, "STRUCT",
            "call id: mediator raw_m is not a value actual")! != 0) return 1;
    if (expect_invalid("value-as-mediator.rza", "res raw, field, 8\nmed raw_m, raw, field\n"
            "proc consume(med input_m:ro):\n    ret\nmov x, 1\ncall consume(x)\nret\n", 6,
            "STRUCT", "call consume: value x is not a mediator actual")! != 0) return 1;
    if (expect_invalid("mediator-return.rza", "res raw, field, 8\nmed raw_m, raw, field\n"
            "proc bad():\n    ret raw_m\n", 4, "STRUCT", "unknown value raw_m")! != 0) return 1;
    if (expect_invalid("mediator-block.rza", "res raw, field, 8\nmed raw_m, raw, field\n"
            "jmp join(raw_m)\njmp done\njoin(value):\n    print value\n    jmp done\n"
            "done:\nret\n", 3, "STRUCT", "unknown value raw_m")! != 0) return 1;
    if (expect_invalid("mediator-scalar.rza", "res raw, field, 8\nmed raw_m, raw, field\n"
            "print raw_m\nret\n", 3, "STRUCT", "unknown value raw_m")! != 0) return 1;
    String escalation = "res raw, field, 8\nmed raw_m, raw, field\n"
        "proc leaf(med input_m:rw):\n    ret\nproc middle(med input_m:ro):\n"
        "    call leaf(input_m)\n    ret\ncall middle(raw_m)\nret\n";
    return expect_invalid("mediator-ro-rw.rza", escalation, 6, "STRUCT",
        "proc middle: call requires rw access to input_m (callee leaf)");
}

fn int? check_return_diagnostics() {
    if (expect_invalid("top-return.rza", "mov x, 1\nret x\n", 2, "STRUCT",
            "top-level ret cannot return a value")! != 0) return 1;
    if (expect_invalid("immediate-return.rza", "proc bad:\n    ret 1\n", 2, "STRUCT",
            "bad name 1")! != 0) return 1;
    String comptime_source = "proc bad:\n    comptime X:i64 = 1\n    ret X\n";
    if (expect_invalid("comptime-return.rza", comptime_source, 3, "STRUCT",
            "comptime value X is not a runtime value")! != 0) return 1;
    return expect_invalid("multiple-return-values.rza", "proc bad:\n    mov x, 1\n    ret x, x\n",
        3, "STRUCT", "bad operands for ret");
}

fn int? check_direct_procedure_diagnostics() {
    String recursive = "proc recur():\n    call recur()\n    ret\nret\n";
    if (expect_invalid("direct-recursion.rza", recursive, 2, "STRUCT",
            "recursive call of recur (frame_reset frees the live arena)")! != 0) return 1;
    String forward = "call later\nproc later:\n    ret\nret\n";
    return expect_invalid("forward-procedure.rza", forward, 1, "STRUCT",
        "call of unknown procedure later");
}

fn int? check_call_cfg_diagnostics() {
    String actual = "proc id(a):\n    ret a\nmov flag, 0\nbrnz flag, defined\n"
        "jmp join\ndefined:\n    mov actual, 42\njoin:\n"
        "call id(actual)\nret\n";
    if (expect_invalid("branch-call-actual.rza", actual, 9, "SCOPE",
            "value actual is not defined on every path (definition at line 7)")! != 0) {
        return 1;
    }
    String result = "proc answer():\n    mov value, 42\n    ret value\n"
        "mov flag, 0\nbrnz flag, defined\njmp join\ndefined:\n"
        "    call result, answer()\njoin:\nprint result\nret\n";
    if (expect_invalid("branch-call-result.rza", result, 10, "SCOPE",
            "value result is not defined on every path (definition at line 8)")! != 0) {
        return 1;
    }
    String returned = "proc choose():\n    mov flag, 0\n    brnz flag, defined\n"
        "    jmp join\ndefined:\n    mov result, 42\njoin:\n    ret result\n"
        "call choose\nret\n";
    return expect_invalid("branch-return-source.rza", returned, 8, "SCOPE",
        "value result is not defined on every path (definition at line 6)");
}

fn int value_artifact_offset(String text, String needle) {
    sz? found = text.index_of(needle);
    if (catch found) return -1;
    assert(found <= int::max);
    return (int)found;
}

fn int? check_frame_free_host_artifact(String library) {
    String header = "RzaResult rza_add(RzaContext *ctx, int64_t v0,";
    String host = artifact_function(library, header);
    String staged = "(void)p_add(ctx, v0, v1, &rza_host_result);";
    String direct = "(void)p_add(ctx, v0, v1, rza_result);";
    bool stages = host.contains("int64_t rza_host_result;") && host.contains(staged) &&
        !host.contains(direct);
    bool staged_ok = expect(stages, "frame-free host must stage the internal result");
    int call = value_artifact_offset(host, staged);
    int check = value_artifact_offset(host, "if (ctx->g_result.code != RZA_OK) goto rza_fault;");
    int decay = value_artifact_offset(host, "rez_decay(&ctx->g_runtime, &ctx->f_P_add);");
    int publish = value_artifact_offset(host, "*rza_result = rza_host_result;");
    bool ordered = call >= 0 && call < check && check < decay && decay < publish &&
        !host.contains("rez_async_drain") && !host.contains("async_drain_single");
    int fault_label = value_artifact_offset(host, "rza_fault:\n");
    bool no_fault_publish = fault_label >= 0 &&
        !host[(sz)fault_label..].contains("*rza_result =");
    bool ordered_ok = expect(ordered && no_fault_publish,
        "frame-free host publishes after cleanup without draining or publishing on fault");
    return staged_ok && ordered_ok ? 0 : 1;
}

fn int? check_shared_epilogue(String body, String name, bool value) {
    String decay_text = string::tformat("rez_decay(&ctx->g_runtime, &ctx->f_P_%s);", name);
    int decay = value_artifact_offset(body, decay_text);
    bool ordered = decay >= 0 && !body.contains("ctx->g_async.count") &&
        !body.contains("rez_async_drain") && !body.contains("async_drain_single");
    if (value) {
        String snapshot = string::tformat("ret_P_%s = v2;", name);
        String publication = string::tformat(
            "if (rza_result != NULL) *rza_result = ret_P_%s;", name);
        int saved = value_artifact_offset(body, snapshot);
        int publish = value_artifact_offset(body, publication);
        ordered = ordered && saved >= 0 && saved < decay && decay < publish;
    }
    int fault_label = value_artifact_offset(body, "rza_fault:\n");
    bool fault_safe = fault_label >= 0 && !body[(sz)fault_label..].contains("*rza_result =") &&
        body[(sz)fault_label..].contains("rez3asm_cancel_async(ctx);");
    bool one_epilogue = text_count(body, "return true;") == 1 &&
        text_count(body, "rza_fault:\n") == 1 && !body.contains("RezAsyncQueue ");
    if (!expect(ordered && fault_safe && one_epilogue,
            "shared value/void snapshot cleanup publication epilogue never drains")) return 1;
    return 0;
}

fn int? check_value_call_artifact() {
    String path = temp_path("value-epilogue.rza");
    write_file(path, VALUE_EPILOGUE_SOURCE)!;
    String core = dstring::temp(emit_artifact(path, temp_path("value-epilogue.c"))!).str_view();
    String add_header = "static bool p_add(RzaContext *ctx, int64_t v0, int64_t v1, "
        "int64_t *rza_result) {";
    String add = artifact_function(core, add_header);
    String legacy = artifact_function(core, "static bool p_legacy(RzaContext *ctx) {");
    bool calls = core.contains("if (!p_add(ctx, v3, v4, &v5)) goto rza_fault;") &&
        core.contains("if (!p_add(ctx, v3, v4, NULL)) goto rza_fault;") &&
        text_count(core, "RezAsyncQueue g_async;") == 1;
    if (!expect(calls, "bound and discarded calls share one program queue")) return 1;
    if (check_shared_epilogue(add, "add", true)! != 0) return 1;
    return check_shared_epilogue(legacy, "legacy", false);
}

fn int? check_value_artifacts() {
    String path = temp_path("value-artifact.rza");
    write_file(path, VALUE_ARTIFACT_SOURCE)!;
    String core = dstring::temp(emit_artifact(path, temp_path("value-artifact.c"))!).str_view();
    if (!expect(core.contains(
            "static bool p_add(RzaContext *ctx, int64_t v0, int64_t v1, int64_t *rza_result) {") &&
            core.contains("    int64_t ret_P_add;\n    ret_P_add = v2;\n") &&
            core.contains("if (rza_result != NULL) *rza_result = ret_P_add;") &&
            core.contains("if (!p_add(ctx, v3, v4, &v5)) goto rza_fault;") &&
            core.contains("if (!p_add(ctx, v3, v4, NULL)) goto rza_fault;") &&
            core.contains("static bool p_legacy(RzaContext *ctx) {"),
            "value call C artifact")) return 1;
    String library = emit_lib_artifact(path, temp_path("value-artifact-lib.c"))!;
    bool signatures = library.contains(
        "RzaResult rza_add(RzaContext *ctx, int64_t v0, int64_t v1, int64_t *rza_result)") &&
        library.contains("RzaResult rza_legacy(RzaContext *ctx)");
    if (!expect(signatures, "value and legacy library signatures")) return 1;
    if (check_frame_free_host_artifact(library)! != 0) return 1;
    return check_value_call_artifact();
}

fn int? check_direct_source(String name, String source, MedModelDirectCase kind,
        int line, String med_name) {
    MedModelWorld world;
    mediator_model_direct_fixture(&world, kind, line, med_name);
    MedModelExpectation expected = mediator_model_expect(&world);
    if (!expect(expected.valid, "direct model accepts directed source")) return 1;
    return check_source(name, source, expected.status, expected.output, expected.error);
}

fn int? check_direct_file(String name, String path, MedModelDirectCase kind,
        int line, String med_name) {
    char[65536] buffer;
    char[] data = read_file(path, buffer[..])!;
    return check_direct_source(name, (String)data, kind, line, med_name);
}

fn int? check_direct_runtime() {
    if (check_direct_source("direct-rings.rza", DIRECT_RING_SOURCE,
            MedModelDirectCase.RING, 0, "")! != 0) return 1;
    if (check_direct_source("direct-alias.rza", ORDERED_ALIAS_SOURCE,
            MedModelDirectCase.ORDERED_ALIAS, 0, "")! != 0) return 1;
    if (check_direct_source("direct-dead-formals.rza", DEAD_FORMAL_SOURCE,
            MedModelDirectCase.DEAD_FORMALS, 0, "")! != 0) return 1;
    if (check_direct_source("direct-short-access.rza", SHORT_ACCESS_SOURCE,
            MedModelDirectCase.SHORT_ACCESS, 4, "input_m")! != 0) return 1;
    if (check_direct_source("direct-empty-access.rza", EMPTY_ACCESS_SOURCE,
            MedModelDirectCase.EMPTY_ACCESS, 5, "input_m")! != 0) return 1;
    if (check_direct_source("direct-short-view.rza", SHORT_VIEW_SOURCE,
            MedModelDirectCase.SHORT_VIEW, 5, "window_m")! != 0) return 1;
    if (check_direct_source("direct-empty-view.rza", EMPTY_VIEW_SOURCE,
            MedModelDirectCase.EMPTY_VIEW, 6, "window_m")! != 0) return 1;
    if (check_direct_source("direct-dead-before-bounds.rza", DEAD_BOUNDS_SOURCE,
            MedModelDirectCase.DEAD_BEFORE_BOUNDS, 6, "input_m")! != 0) return 1;
    if (check_direct_source("direct-partial-write.rza", PARTIAL_WRITE_SOURCE,
            MedModelDirectCase.PARTIAL_WRITE, 14, "first_m")! != 0) return 1;
    if (check_direct_source("sync-dead-entry.rza", SYNC_DEAD_ENTRY_SOURCE,
            MedModelDirectCase.SYNC_DEAD_ENTRY, 10, "")! != 0) return 1;
    if (check_direct_source("sync-first-dead.rza", SYNC_FIRST_DEAD_SOURCE,
            MedModelDirectCase.SYNC_FIRST_DEAD, 8, "")! != 0) return 1;
    return check_direct_source("sync-alias.rza", SYNC_ALIAS_SOURCE,
        MedModelDirectCase.SYNC_ALIAS, 4, "");
}

fn int? check_async_runtime() {
    if (check_direct_source("async-forward.rza", ASYNC_FORWARD_SOURCE,
            MedModelDirectCase.ASYNC_FORWARD, 0, "")! != 0) return 1;
    if (check_direct_source("async-view.rza", ASYNC_VIEW_SOURCE,
            MedModelDirectCase.ASYNC_VIEW, 0, "")! != 0) return 1;
    if (check_direct_source("async-enqueue-dead.rza", ASYNC_ENQUEUE_DEAD_SOURCE,
            MedModelDirectCase.ASYNC_ENQUEUE_DEAD, 9, "input_m")! != 0) return 1;
    if (check_direct_source("async-stale.rza", ASYNC_STALE_SOURCE,
            MedModelDirectCase.ASYNC_STALE, 0, "")! != 0) return 1;
    if (check_direct_file("async-execution-dead.rza", "tests/fixtures/async/view_async_abort.rza",
            MedModelDirectCase.ASYNC_EXECUTION_DEAD, 18, "produced_m")! != 0) return 1;
    if (check_direct_file("async-model-fifo.rza", "tests/fixtures/async/async_fifo.rza",
            MedModelDirectCase.ASYNC_FIFO, 0, "")! != 0) return 1;
    return check_direct_file("async-model-cancel.rza",
        "tests/fixtures/procedures/value_async_fault.rza",
        MedModelDirectCase.ASYNC_CANCEL, 14, "");
}

fn int? check_concrete_async_artifacts() {
    String core = emit_artifact("tests/fixtures/library/lib_async.rza",
        temp_path("concrete-async.c"))!;
    String library = emit_lib_artifact("tests/fixtures/library/lib_async.rza",
        temp_path("concrete-async-lib.c"))!;
    String[] generated = { core, library };
    foreach (artifact : generated) {
        String callback = artifact_function(artifact,
            "static RzaResult ac_body_1(RzaContext *ctx) {");
        bool direct = callback.contains(
                "void *p_x_m = rez_deref_cell(ctx->ac_state_1.meds[0]);") &&
            !callback.contains("[[maybe_unused]] RezCellMed m_x_m = ctx->ac_state_1.meds[0];") &&
            callback.contains("memcpy(&v0, (char*)p_x_m + 0, 8);") &&
            callback.contains("memcpy((char*)p_x_m + 0, &v1, 8);");
        if (!expect(direct, "concrete async callback retains base task-state access")) return 1;
    }
    String faults = emit_lib_artifact("tests/fixtures/library/lib_async_fault.rza",
        temp_path("concrete-async-fault-lib.c"))!;
    bool all_direct = text_count(faults, "rez_deref_cell(ctx->ac_state_") == 4 &&
        !faults.contains("[[maybe_unused]] RezCellMed m_x_m = ctx->ac_state_");
    if (!expect(all_direct, "all concrete async fault callbacks retain direct access")) return 1;
    return 0;
}

fn int? check_async_artifacts() {
    if (check_concrete_async_artifacts()! != 0) return 1;
    String path = temp_path("async-forward-artifact.rza");
    write_file(path, ASYNC_FORWARD_SOURCE)!;
    String core = dstring::temp(emit_artifact(path, temp_path("async-forward.c"))!).str_view();
    String callback = artifact_function(core, "static RzaResult ac_body_1(RzaContext *ctx) {");
    bool owned = core.contains("typedef struct { RezCellMed meds[2]; } AcState_1;") &&
        core.contains("rez_cell_med_copy(&ctx->ac_state_1.meds[0], &m_Pleaf_0);") &&
        core.contains("rez_cell_med_copy(&ctx->ac_state_1.meds[1], &m_Pleaf_1);") &&
        core.contains("    RezCellMed ac_med_m_Pleaf_0 = ctx->ac_state_1.meds[0];") &&
        core.contains("    RezCellMed ac_med_m_Pleaf_1 = ctx->ac_state_1.meds[1];") &&
        callback.contains("rez_deref_cell(ac_med_m_Pleaf_0)") &&
        callback.contains("rez_deref_cell(ac_med_m_Pleaf_1)") &&
        callback.contains("rez_cell_bounds(ac_med_m_Pleaf_0") &&
        callback.contains("rez_cell_bounds(ac_med_m_Pleaf_1") &&
        !callback.contains("rez_cell_bounds(m_Pleaf_") &&
        !callback.contains("rez_cell_med_copy") && !core.contains("RezCellMed *meds");
    if (!expect(owned, "async task records own formal values and receive no OUT update")) return 1;
    path = temp_path("async-view-artifact.rza");
    write_file(path, ASYNC_VIEW_SOURCE)!;
    core = dstring::temp(emit_artifact(path, temp_path("async-view.c"))!).str_view();
    callback = artifact_function(core, "static RzaResult ac_body_1(RzaContext *ctx) {");
    bool view_owned = core.contains("typedef struct { RezCellMed meds[1]; } AcState_1;") &&
        core.contains("rez_cell_med_copy(&ctx->ac_state_1.meds[0], "
            "&ctx->m_P_captureXwindow_m);") &&
        core.contains(
            "    RezCellMed ac_med_m_P_captureXwindow_m = ctx->ac_state_1.meds[0];") &&
        callback.contains("rez_deref_cell(ac_med_m_P_captureXwindow_m)") &&
        !callback.contains("RezCellMed m_P_captureXwindow_m =") &&
        !core.contains("RezCellMed *meds") && !core.contains("ctx->ac_state_1.meds[0] = &");
    if (!expect(view_owned,
            "async view capture copies its local view instead of storing a pointer")) {
        return 1;
    }
    return 0;
}

fn int? check_async_cascade_diagnostics() {
    if (expect_invalid("async-non-field-actual.rza", ASYNC_NON_FIELD_SOURCE, 15, "I3",
            "call outer: async mediator local_m requires field-owned owner and home")! != 0) {
        return 1;
    }
    String duplicate = "proc bad(med input_m:ro):\n"
        "acasc duplicate: input_m,input_m -> out\nendc\nret\nret\n";
    if (expect_invalid("async-formal-duplicate.rza", duplicate, 2, "DUP",
            "cascade duplicate: duplicate input link input_m")! != 0) return 1;
    String strengthening = "proc bad(med input_m:ro):\n"
        "acasc bad: input_m -> out\nmov one, 1\nstore [input_m + 0], one\nendc\nret\nret\n";
    return expect_invalid("async-ro-rw.rza", strengthening, 4, "STRUCT",
        "proc bad: store via read-only mediator input_m");
}

fn int? check_sync_cascade_diagnostics() {
    String duplicate = "proc bad(med input_m:rw):\n"
        "casc duplicate: input_m,input_m -> out[bad]\nendc\nret\nret\n";
    if (expect_invalid("sync-formal-duplicate.rza", duplicate, 2, "DUP",
            "cascade duplicate: duplicate input link input_m")! != 0) return 1;
    String concrete = "cav temporary, field\nres dead, temporary, 8\n"
        "med dead_m, dead, temporary\ndecay temporary\n"
        "casc direct: dead_m -> direct_out[field]\nendc\nret\n";
    return expect_invalid("sync-concrete-dead.rza", concrete, 5, "I3",
        "sync cascade aborted: dead link on entry direct dead_m");
}

fn bool library_diagnostic(ProcessResult result) {
    return result.status == 1 && result.stdout_text.len == 0 &&
        normalize_lines(result.stderr_text) ==
            "VIOLATION line 0 [STRUCT]: --emit-lib does not support mediator formals";
}

fn int? check_library_rejection(String name, String source) {
    String path = temp_path(string::tformat("%s-lib.rza", name));
    String absent = temp_path(string::tformat("%s-lib-absent.c", name));
    String absent_h = artifact_header_path(absent);
    String sentinel = temp_path(string::tformat("%s-lib-sentinel.c", name));
    String sentinel_h = artifact_header_path(sentinel);
    write_file(path, source)!;
    ProcessResult missing = run_simple({compiler_path(), path, "--emit-lib", "-o", absent})!;
    bool valid = library_diagnostic(missing);
    if (!expect(valid, "library rejection with nonexistent output")) print_result(missing);
    valid = expect(!path::exists(path::tnew(absent)!) &&
        !path::exists(path::tnew(absent_h)!),
        "library rejection creates no output") && valid;
    String contents = "sentinel: existing library artifact\n";
    write_file(sentinel, contents)!;
    write_file(sentinel_h, contents)!;
    ProcessResult existing = run_simple({compiler_path(), path, "--emit-lib", "-o", sentinel})!;
    bool diagnostic = library_diagnostic(existing);
    if (!expect(diagnostic, "library rejection with sentinel output")) print_result(existing);
    valid = diagnostic && valid;
    char[128] c_buffer;
    char[128] h_buffer;
    bool preserved = path::exists(path::tnew(sentinel)!) &&
        path::exists(path::tnew(sentinel_h)!);
    if (preserved) {
        char[] c_data = read_file(sentinel, c_buffer[..])!;
        char[] h_data = read_file(sentinel_h, h_buffer[..])!;
        preserved = (String)c_data == contents && (String)h_data == contents;
    }
    valid = expect(preserved, "library rejection preserves sentinel bytes") && valid;
    return valid ? 0 : 1;
}

fn int? check_library_boundary() {
    String[] names = { "called", "unused", "uncalled" };
    String[] sources = {
        "res raw, field, 8\nmed raw_m, raw, field\n"
            "proc called(med input_m:ro):\n    load result, [input_m + 0]\n"
            "    ret result\ncall answer, called(raw_m)\nret\n",
        "res raw, field, 8\nmed raw_m, raw, field\n"
            "proc unused(med input_m:ro):\n    mov result, 42\n    ret result\n"
            "call unused(raw_m)\nret\n",
        "proc uncalled(med input_m:ro):\n    ret\nret\n"
    };
    int status = 0;
    for (sz i = 0; i < sources.len; i++) {
        if (check_library_rejection(names[i], sources[i])! != 0) status = 1;
    }
    return status;
}

fn String abi_shape_header(String cname, String proc_name) {
    return string::tformat(
        "static bool %s(RzaContext *ctx, RezCellMed m_P%s_0, int64_t v0, "
        "RezCellMed m_P%s_2, int64_t v1, RezCellMed m_P%s_4, int64_t *rza_result) {",
        cname, proc_name, proc_name, proc_name);
}

fn int? check_ordered_abi_source(String name, String source, bool frame_free) {
    if (check_valid_source(string::tformat("%s-abi.rza", name), source, "42")! != 0) return 1;
    String path = temp_path(string::tformat("%s-abi-artifact.rza", name));
    write_file(path, source)!;
    String core = emit_artifact(path, temp_path(string::tformat("%s-abi.c", name)))!;
    String signature = abi_shape_header(string::tformat("p_%s", name), name);
    String body = artifact_function(core, signature);
    String bound = string::tformat(
        "if (!p_%s(ctx, ctx->m_raw_m, v3, ctx->m_raw_m, v4, ctx->m_raw_m, &v5)) "
        "goto rza_fault;", name);
    String discarded = string::tformat(
        "if (!p_%s(ctx, ctx->m_raw_m, v3, ctx->m_raw_m, v4, ctx->m_raw_m, NULL)) "
        "goto rza_fault;", name);
    bool lifecycle = frame_free ? !body.contains("rez_frame_reset") :
        body.contains(string::tformat("rez_frame_reset(&ctx->g_runtime, &ctx->f_P_%s", name));
    bool valid = body.len > 0 && lifecycle && core.contains(bound) &&
        core.contains(discarded) &&
        !core.contains(string::tformat("RzaResult rza_%s(", name)) &&
        !core.contains("&ctx->m_raw_m") && !core.contains("static RezCellMed m_P");
    if (!expect(valid, "ordered normal/frame-free internal ABI artifact")) return 1;
    return 0;
}

fn int? check_crc_abi_artifact(String core) {
    String portable = artifact_function(core,
        abi_shape_header("p_crc_shape_crc0_portable", "crc_shape"));
    String hardware = artifact_function(core,
        abi_shape_header("p_crc_shape_crc0_sse42", "crc_shape"));
    String dispatch = artifact_function(core, abi_shape_header("p_crc_shape", "crc_shape"));
    String args = "ctx, m_Pcrc_shape_0, v0, m_Pcrc_shape_2, v1, "
        "m_Pcrc_shape_4, rza_result";
    bool variants = portable.len > 0 && hardware.len > 0 && dispatch.len > 0 &&
        portable.contains("rez_crc32c_u64(&ctx->g_runtime, v0, v1)") &&
        !portable.contains("rez_crc32c_u64_x86") &&
        hardware.contains("rez_crc32c_u64_x86(v0, v1)");
    bool hardware_forward = dispatch.contains(
        string::tformat("return p_crc_shape_crc0_sse42(%s);", args));
    bool portable_forward = dispatch.contains(
        string::tformat("return p_crc_shape_crc0_portable(%s);", args));
    bool forwards = hardware_forward && portable_forward;
    bool closed = !core.contains("RzaResult rza_crc_shape(") &&
        !core.contains("static RezCellMed m_P");
    if (!expect(variants && forwards && closed,
            "portable/hardware CRC and dispatcher preserve ordered mediator ABI")) return 1;
    return 0;
}

fn int? run_crc_abi_driver(String core) {
    sz? main_start = core.index_of("int main(void) {");
    if (catch main_start) {
        expect(false, "generated main anchor for internal CRC driver");
        return 1;
    }
    DString driver = dstring::temp(core[:main_start]);
    driver.append_string(CRC_ABI_HOST);
    String generated = temp_path("crc-abi-driver.c");
    String executable = temp_path("crc-abi-driver.exe");
    write_file(generated, driver.str_view())!;
    ProcessResult compiled = compile_c(generated, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "mediator ABI driver compilation with zero warnings")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_simple({executable})!;
    String output = normalize_lines(runtime.stdout_text);
    bool expected = output == "MEDIATOR_ABI_CRC_OK hardware=0" ||
        output == "MEDIATOR_ABI_CRC_OK hardware=1";
    if (!expect(runtime.status == 0 && runtime.stderr_text.len == 0 && expected,
            "mediator CRC portable/hardware execution and 56-byte mediator layout")) {
        print_result(runtime);
        return 1;
    }
    io::printn(output);
    return 0;
}

fn int? check_complete_internal_abi() {
    if (check_ordered_abi_source("free_shape", FRAME_FREE_ABI_SOURCE, true)! != 0) return 1;
    if (check_ordered_abi_source("normal", FRAME_OWNING_ABI_SOURCE, false)! != 0) return 1;
    String path = temp_path("crc-abi.rza");
    write_file(path, CRC_ABI_SOURCE)!;
    String core = dstring::temp(emit_artifact(path, temp_path("crc-abi.c"))!).str_view();
    if (check_crc_abi_artifact(core)! != 0) return 1;
    return run_crc_abi_driver(core);
}

fn int? check_direct_artifacts() {
    String path = temp_path("direct-artifact.rza");
    write_file(path, DIRECT_ARTIFACT_SOURCE)!;
    String core = dstring::temp(emit_artifact(path, temp_path("direct-artifact.c"))!).str_view();
    String signature = "static bool p_mixed(RzaContext *ctx, RezCellMed m_Pmixed_0, "
        "int64_t v0, RezCellMed m_Pmixed_2, int64_t v1, RezCellMed m_Pmixed_4, "
        "int64_t *rza_result) {";
    String bound = "if (!p_mixed(ctx, ctx->m_raw_m, v3, ctx->m_raw_m, v4, ctx->m_raw_m, &v5)) "
        "goto rza_fault;";
    String discarded = "if (!p_mixed(ctx, ctx->m_raw_m, v3, ctx->m_raw_m, v4, ctx->m_raw_m, NULL)) "
        "goto rza_fault;";
    String hardware = "return p_mixed_crc0_sse42(ctx, m_Pmixed_0, v0, "
        "m_Pmixed_2, v1, m_Pmixed_4, rza_result);";
    String portable = "return p_mixed_crc0_portable(ctx, m_Pmixed_0, v0, "
        "m_Pmixed_2, v1, m_Pmixed_4, rza_result);";
    bool ordered = core.contains(signature) && core.contains(bound) &&
        core.contains(discarded) && core.contains(hardware) && core.contains(portable) &&
        !core.contains("&ctx->m_raw_m") && !core.contains("static RezCellMed m_Pmixed");
    if (!expect(ordered, "ordered by-value mediator signatures forwarding and calls")) return 1;
    String mixed = artifact_function(core, signature);
    if (!expect(mixed.len > 0 && !mixed.contains("rez_deref_cell"),
            "unused mixed formals have no call-entry dereference")) return 1;
    path = temp_path("direct-dead-artifact.rza");
    write_file(path, DEAD_FORMAL_SOURCE)!;
    core = dstring::temp(emit_artifact(path, temp_path("direct-dead-artifact.c"))!).str_view();
    String unused = artifact_function(core,
        "static bool p_unused(RzaContext *ctx, RezCellMed m_Punused_0, "
        "int64_t *rza_result) {");
    String inspect = artifact_function(core,
        "static bool p_inspect(RzaContext *ctx, RezCellMed m_Pinspect_0) {");
    bool no_entry = unused.len > 0 && !unused.contains("rez_deref_cell") &&
        inspect.len > 0 && inspect.contains("rez_deref_cell(m_Pinspect_0)") &&
        !inspect.contains("void *p_input_m");
    if (!expect(no_entry, "dead formals are dereferenced only by their operations")) return 1;
    return 0;
}

fn int? procedure_calls_run() {
    reset_temp_dir()!;
    if (mediator_model_known_answers() != 0) return 1;
    if (check_direct_runtime()! != 0) return 1;
    if (check_async_runtime()! != 0) return 1;
    if (check_sync_cascade_diagnostics()! != 0) return 1;
    if (check_async_cascade_diagnostics()! != 0) return 1;
    if (check_direct_artifacts()! != 0) return 1;
    if (check_async_artifacts()! != 0) return 1;
    if (check_header_matrix()! != 0) return 1;
    if (check_nested_and_zero()! != 0) return 1;
    if (check_parameter_boundary()! != 0) return 1;
    if (check_header_diagnostics()! != 0) return 1;
    if (check_call_diagnostics()! != 0) return 1;
    if (check_mediator_actual_diagnostics()! != 0) return 1;
    if (check_mediator_actual_validation()! != 0) return 1;
    if (check_mediator_symbolic_extent_validation()! != 0) return 1;
    if (check_return_diagnostics()! != 0) return 1;
    if (check_direct_procedure_diagnostics()! != 0) return 1;
    if (check_call_cfg_diagnostics()! != 0) return 1;
    if (check_value_async_abort()! != 0) return 1;
    if (check_value_discard()! != 0) return 1;
    if (check_crc_value_runtime()! != 0) return 1;
    if (check_value_artifacts()! != 0) return 1;
    if (check_complete_internal_abi()! != 0) return 1;
    if (check_library_boundary()! != 0) return 1;
    io::printn("PROCEDURE_CALLS OK");
    return 0;
}

fn int procedure_calls_main() {
    defer (void)cleanup_temp_dir();
    int? status = procedure_calls_run();
    if (catch status) {
        io::eprintn("PROCEDURE_CALLS FAILED");
        return 1;
    }
    return status;
}
