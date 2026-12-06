module rza_tests;

import std::io;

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
const String CRC_VALUE_HOST = "\nstatic int exercise_crc_value(void) {\n"
    "    int64_t word = INT64_C(0x3837363534333231);\n"
    "    int64_t result = INT64_C(0x0123456789abcdef);\n"
    "    RzaResult status = rza_crc_value(INT64_C(0xffffffff), word, &result);\n"
    "    if (status.code != RZA_OK || result != INT64_C(1619493018)) return 1;\n"
    "    status = rza_crc_value(INT64_C(0xffffffff), word, NULL);\n"
    "    if (status.code != RZA_OK) return 2;\n"
    "    result = INT64_C(0x0123456789abcdef);\n"
    "    status = rza_crc_fault(INT64_C(0xffffffff), word, &result);\n"
    "    if (status.code != RZA_FAULT_ARITHMETIC_OVERFLOW || status.line != 8) return 3;\n"
    "    if (result != INT64_C(0x0123456789abcdef)) return 4;\n"
    "    status = rza_crc_fault(INT64_C(0xffffffff), word, NULL);\n"
    "    if (status.code != RZA_FAULT_ARITHMETIC_OVERFLOW || status.line != 8) return 5;\n"
    "    return 0;\n}\n\nint main(void) {\n"
    "    if (rza_boot().code != RZA_OK) return 10;\n"
    "    bool hardware = rez_crc32c_hardware();\n"
    "#if REZ_CRC32C_X86\n    rez_crc32c_hw = 0;\n#endif\n"
    "    int status = exercise_crc_value();\n    if (status != 0) return 20 + status;\n"
    "#if REZ_CRC32C_X86\n    if (hardware) {\n        rez_crc32c_hw = 1;\n"
    "        status = exercise_crc_value();\n"
    "        if (status != 0) return 40 + status;\n    }\n#endif\n"
    "    printf(\"CRC32C_VALUE_OK hardware=%d\\n\", hardware ? 1 : 0);\n"
    "    return 0;\n}\n";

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
    return check_source("value-async-abort.rza", ASYNC_ABORT_SOURCE, 0, "1\n42\n0",
        "ABORT line 10: cascade blocked: dead mediator out_m");
}

fn int? check_value_discard() {
    return check_valid_source("value-discard.rza", VALUE_EPILOGUE_SOURCE,
        "40\n42\n40\nALIVE\nALIVE");
}

fn int? check_crc_value_runtime() {
    String path = temp_path("crc-value.rza");
    write_file(path, CRC_VALUE_SOURCE)!;
    String library = emit_lib_artifact(path, temp_path("crc-value-lib.c"))!;
    DString driver = dstring::temp(library);
    driver.append_string(CRC_VALUE_HOST);
    String generated = temp_path("crc-value-driver.c");
    String executable = temp_path("crc-value-driver.exe");
    write_file(generated, driver.str_view())!;
    ProcessResult compiled = compile_c(generated, executable)!;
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
    String header = "RzaResult rza_add(int64_t v0, int64_t v1, int64_t *rza_result) {";
    String host = artifact_function(library, header);
    String staged = "(void)p_add(v0, v1, &rza_host_result);";
    String direct = "(void)p_add(v0, v1, rza_result);";
    bool stages = host.contains("int64_t rza_host_result;") && host.contains(staged) &&
        !host.contains(direct);
    bool staged_ok = expect(stages, "frame-free host must stage the internal result");
    int call = value_artifact_offset(host, staged);
    int drain = value_artifact_offset(host, "if (g_async.count != 0)");
    int check = value_artifact_offset(host, "if (g_result.code != RZA_OK) goto rza_fault;");
    int decay = value_artifact_offset(host, "rez_decay(&f_P_add);");
    int publish = value_artifact_offset(host, "*rza_result = rza_host_result;");
    bool ordered = call >= 0 && call < drain && drain < check && check < decay &&
        decay < publish;
    int fault_label = value_artifact_offset(host, "rza_fault:\n");
    bool no_fault_publish = fault_label >= 0 &&
        !host[(sz)fault_label..].contains("*rza_result =");
    bool ordered_ok = expect(ordered && no_fault_publish,
        "frame-free host publishes after cleanup and never on its fault path");
    return staged_ok && ordered_ok ? 0 : 1;
}

fn int? check_shared_epilogue(String body, String name, bool value) {
    int drain = value_artifact_offset(body, "if (g_async.count != 0)");
    String decay_text = string::tformat("rez_decay(&f_P_%s);", name);
    int decay = value_artifact_offset(body, decay_text);
    bool ordered = drain >= 0 && drain < decay;
    if (value) {
        String snapshot = string::tformat("ret_P_%s = v2;", name);
        String publication = string::tformat(
            "if (rza_result != NULL) *rza_result = ret_P_%s;", name);
        int saved = value_artifact_offset(body, snapshot);
        int publish = value_artifact_offset(body, publication);
        ordered = ordered && saved >= 0 && saved < drain && decay < publish;
    }
    int fault_label = value_artifact_offset(body, "rza_fault:\n");
    bool fault_safe = fault_label >= 0 && !body[(sz)fault_label..].contains("*rza_result =") &&
        body[(sz)fault_label..].contains("rez3asm_cancel_async();");
    bool one_epilogue = text_count(body, "return true;") == 1 &&
        text_count(body, "rza_fault:\n") == 1 && !body.contains("RezAsyncQueue ");
    if (!expect(ordered && fault_safe && one_epilogue,
            "shared value/void snapshot drain cleanup publication epilogue")) return 1;
    return 0;
}

fn int? check_value_call_artifact() {
    String path = temp_path("value-epilogue.rza");
    write_file(path, VALUE_EPILOGUE_SOURCE)!;
    String core = dstring::temp(emit_artifact(path, temp_path("value-epilogue.c"))!).str_view();
    String add_header = "static bool p_add(int64_t v0, int64_t v1, "
        "int64_t *rza_result) {";
    String add = artifact_function(core, add_header);
    String legacy = artifact_function(core, "static bool p_legacy(void) {");
    bool calls = core.contains("if (!p_add(v3, v4, &v5)) goto rza_fault;") &&
        core.contains("if (!p_add(v3, v4, NULL)) goto rza_fault;") &&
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
            "static bool p_add(int64_t v0, int64_t v1, int64_t *rza_result) {") &&
            core.contains("    int64_t ret_P_add;\n    ret_P_add = v2;\n") &&
            core.contains("if (rza_result != NULL) *rza_result = ret_P_add;") &&
            core.contains("if (!p_add(v3, v4, &v5)) goto rza_fault;") &&
            core.contains("if (!p_add(v3, v4, NULL)) goto rza_fault;") &&
            core.contains("static bool p_legacy(void) {"), "value call C artifact")) return 1;
    String library = emit_lib_artifact(path, temp_path("value-artifact-lib.c"))!;
    bool signatures = library.contains(
        "RzaResult rza_add(int64_t v0, int64_t v1, int64_t *rza_result)") &&
        library.contains("RzaResult rza_legacy(void)");
    if (!expect(signatures, "value and legacy library signatures")) return 1;
    if (check_frame_free_host_artifact(library)! != 0) return 1;
    return check_value_call_artifact();
}

fn int? procedure_calls_run() {
    reset_temp_dir()!;
    if (mediator_model_known_answers() != 0) return 1;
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
