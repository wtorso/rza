module rza_tests;

import std::core::dstring;
import std::io;
import std::io::file;

const String FUZZ_SEED = "cav main, field\n"
    "res x, main, 16\n"
    "med x_m, x, main\n"
    "mov input, 42\n"
    "store [x_m + 0], input\n"
    "load result, [x_m + 0]\n"
    "print result\n"
    "decay main\n"
    "ret\n";

const String LAYOUT_FUZZ_SEED = "layout Entry: key:i64, value:i64\n"
    "res x, field, Entry[2]\nmed x_m, x, field\n"
    "mov input, 42\nmov index, 1\nstore [x_m + index].value, input\n"
    "load result, [x_m + 0].key\nprint result\nret\n";

struct Rng {
    ulong state;
}

fn ulong Rng.next(&self) {
    ulong x = self.state;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    self.state = x;
    return x * 2685821657736338717;
}

fn int Rng.below(&self, int limit) {
    return (int)(self.next() % (ulong)limit);
}

fn int? check_fuzz(String text, bool emit, String diagnostic,
        bool expect_success, long max_output) {
    String path = temp_path("case.rza");
    write_file(path, text)!;
    String generated = temp_path("case.c");
    String[] check = { compiler_path(), path };
    String[] emit_cmd = { compiler_path(), path, "--emit-c", "-o", generated };
    ProcessResult result = run_simple(emit ? emit_cmd : check)!;
    if (expect_success) {
        if (!expect(result.status == 0, "fuzz emit failed")) {
            print_result(result);
            return 1;
        }
        if (max_output > 0) {
            long size = file::get_size(generated)!;
            if (!expect(size <= max_output, "fuzz generated output exceeds bound")) return 1;
        }
        return 0;
    }
    if (diagnostic.len > 0) {
        if (!expect(result.status == 1 && result.stderr_text.contains(diagnostic),
                "fuzz diagnostic mismatch")) return 1;
        return 0;
    }
    if (!expect(result.status == 0 || result.status == 1, "fuzz exit outside 0/1")) {
        return 1;
    }
    return 0;
}

fn int? check_fuzz_exact(String text, String expected) {
    String path = temp_path("exact.rza");
    write_file(path, text)!;
    ProcessResult result = run_simple({ compiler_path(), path })!;
    bool valid = result.status == 1 && result.stdout_text.len == 0 &&
        normalize_lines(result.stderr_text) == normalize_lines(expected);
    if (!expect(valid, "fuzz exact diagnostic")) {
        print_result(result);
        return 1;
    }
    return 0;
}

fn int? check_generated_execution(String text, String expected) {
    String path = temp_path("generated.rza");
    String generated = temp_path("generated.c");
    String executable = temp_path("generated.exe");
    write_file(path, text)!;
    ProcessResult emitted = run_simple({
        compiler_path(), path, "--emit-c", "-o", generated,
    })!;
    if (!expect(emitted.status == 0 && emitted.stderr_text.len == 0,
            "generated-style emission")) {
        print_result(emitted);
        return 1;
    }
    ProcessResult compiled = compile_c(generated, executable)!;
    if (!expect(compiled.status == 0 && compiled.stderr_text.len == 0,
            "generated-style C compilation")) {
        print_result(compiled);
        return 1;
    }
    ProcessResult runtime = run_program({ executable })!;
    bool valid = runtime.status == 0 && runtime.stderr_text.len == 0 &&
        normalize_lines(runtime.stdout_text) == normalize_lines(expected);
    if (!expect(valid, "generated-style execution")) {
        print_result(runtime);
        return 1;
    }
    return 0;
}

fn int? run_mutations(Rng* rng) {
    String alphabet = "[]%,:+-x09.\n";
    String[] seeds = { FUZZ_SEED, LAYOUT_FUZZ_SEED };
    foreach (seed : seeds) {
        for (int case_index = 0; case_index < 80; case_index++) {
            DString text = dstring::temp(seed);
            int changes = rng.below(7) + 1;
            for (int i = 0; i < changes; i++) {
                sz pos = (sz)rng.below((int)text.len() + 1);
                if (rng.below(2) == 1) {
                    String current = text.str_view();
                    DString changed = dstring::temp(current[:pos]);
                    changed.append_char(alphabet[rng.below((int)alphabet.len)]);
                    changed.append(current[pos..]);
                    text = changed;
                } else if (text.len() > 0 && pos < text.len()) {
                    text.delete(pos);
                }
            }
            if (check_fuzz(text.str_view(), false, "", false, 0)! != 0) return 1;
        }
    }
    return 0;
}

fn int? run_token_cases(Rng* rng) {
    String[] tokens = {
        "cav main, field", "res x, main, 16", "med x_m, x, main",
        "load first, [x_m + 0]", "store [x_m + 0], first", "print first",
        "proc worker:", "casc c: x_m -> out[field]", "acasc c: x_m -> out",
        "endc", "ret", "decay main", "jmp nowhere", "label:", "mov first, 1",
        "add second, first, 2", "crc32c third, first, second", "loadb first, [x_m + 1]",
        "raise x, field",
        "cav", "", "; comment", "out[field]junk", "@invalid", "2147483648",
        "layout Entry: key:i64, value:i64", "res entries, field, Entry[2]",
        "load first, [entries_m + 0].key", "store [entries_m + second].value, first",
        "layout Entry: key:u32", "Entry[0]",
    };
    for (int case_index = 0; case_index < 80; case_index++) {
        DString text = dstring::temp();
        int lines = rng.below(39) + 1;
        for (int i = 0; i < lines; i++) {
            text.append(tokens[rng.below((int)tokens.len)]);
            text.append("\n");
        }
        if (check_fuzz(text.str_view(), false, "", false, 0)! != 0) return 1;
    }
    return 0;
}

fn String deep_source(bool reverse) {
    DString text = dstring::temp("cav f0, field\n");
    for (int i = 1; i < 4000; i++) text.appendf("cav f%d, f%d\n", i, i - 1);
    if (reverse) {
        for (int i = 3999; i >= 0; i--) text.appendf("decay f%d\n", i);
    } else {
        text.append("decay f0\n");
    }
    text.append("ret\n");
    return text.str_view();
}

fn String generated_values_only(int count) {
    DString text = dstring::temp();
    for (int i = 0; i < count; i++) text.appendf("mov value%d, %d\n", i, i);
    return text.str_view();
}

fn int? run_capacity_cases() {
    if (check_fuzz(deep_source(false), true, "", true, 0)! != 0) return 1;
    if (check_fuzz(deep_source(true), true, "", true, 4000 * 512)! != 0) return 1;
    DString huge = dstring::temp();
    huge.append_char_repeat(';', 1048577);
    if (check_fuzz(huge.str_view(), false, "source exceeds 1048576 bytes",
            false, 0)! != 0) return 1;
    DString instructions = dstring::temp();
    instructions.append("mov value, 1\n");
    for (int i = 1; i < 16385; i++) instructions.append("print value\n");
    if (check_fuzz(instructions.str_view(), false, "too many instructions",
            false, 0)! != 0) return 1;
    DString cascade = dstring::temp("cav m, field\nres x, m, 8\n"
        "med x_m, x, m\ncasc c: x_m -> out[m]\n");
    cascade.append("mov value, 1\n");
    for (int i = 1; i < 16380; i++) cascade.append("print value\n");
    cascade.append("endc\n");
    if (check_fuzz(cascade.str_view(), false, "too many instructions",
            false, 0)! != 0) return 1;
    if (check_generated_execution(generated_values_only(16384), "")! != 0) return 1;
    if (check_fuzz_exact(generated_values_only(16385),
            "VIOLATION line 16385 [STRUCT]: too many values")! != 0) return 1;
    return 0;
}

fn String generated_value_cfg(int count) {
    DString text = dstring::temp();
    for (int i = 0; i < count; i++) text.appendf("mov value%d, %d\n", i, i);
    text.append("jmp loop(value0, value1, value2)\n");
    text.append("loop(a, b, c):\nadd next, a, b\n");
    text.append("brnz a, loop(b, c, next)\nret\n");
    return text.str_view();
}

fn String generated_proc_chain(int count) {
    DString text = dstring::temp("proc p0(value):\nadd result, value, 1\nret result\n");
    for (int i = 1; i < count; i++) {
        text.appendf("proc p%d(value):\ncall forwarded, p%d(value)\n", i, i - 1);
        text.append("add result, forwarded, 1\nret result\n");
    }
    text.appendf("mov input, 0\ncall answer, p%d(input)\nprint answer\nret\n", count - 1);
    return text.str_view();
}

fn String generated_proc_chain_expected(int count) {
    long result = 0;
    for (int i = 0; i < count; i++) result++;
    return string::tformat("%d", result);
}

fn String generated_storage_views(int count) {
    DString text = dstring::temp("res raw, field, 1024\nmed raw_m, raw, field\n");
    for (int i = 0; i < count; i++) {
        text.appendf("cav frame%d, field\nres cell%d, frame%d, 8\n", i, i, i);
        text.appendf("med cell%d_m, cell%d, frame%d\n", i, i, i);
    }
    text.append("view view0_m, raw_m, 0, 1024\n");
    for (int i = 1; i < count; i++) {
        text.appendf("view view%d_m, view%d_m, 0, %d\n", i, i - 1, 1024 - i);
    }
    text.append("ret\n");
    return text.str_view();
}

fn String generated_async_reuse() {
    return "res state, field, 8\nmed state_m, state, field\n"
        "mov outer, 40\nmov trips, 4\njmp loop()\nloop():\n"
        "acasc bump: state_m -> out\nload current, [state_m + 0]\n"
        "add next, current, outer\nstore [state_m + 0], next\nprint outer\nendc\n"
        "med out_m, out, field\nawait done\nload total, [state_m + 0]\n"
        "slt again, total, 160\nbrnz again, loop()\nret\n";
}

fn String generated_cfg_bypass(int count) {
    DString text = dstring::temp("mov flag, 0\n");
    for (int i = 0; i < count; i++) text.appendf("mov value%d, %d\n", i, i);
    text.append("brnz flag, defined\njmp join\ndefined:\n");
    text.append("mov branch_only, 42\njoin:\nprint branch_only\nret\n");
    return text.str_view();
}

fn int? run_generated_cases() {
    if (check_generated_execution(generated_value_cfg(512), "")! != 0) return 1;
    if (check_generated_execution(generated_proc_chain(96),
            generated_proc_chain_expected(96))! != 0) return 1;
    if (check_generated_execution(generated_storage_views(40), "")! != 0) return 1;
    if (check_generated_execution(generated_async_reuse(), "40\n40\n40\n40\n")! != 0) {
        return 1;
    }
    DString expected = dstring::temp("VIOLATION line 135 [SCOPE]: value branch_only ");
    expected.append("is not defined on every path (definition at line 133)");
    if (check_fuzz_exact(generated_cfg_bypass(128), expected.str_view())! != 0) return 1;
    return 0;
}

fn int fuzz_main() {
    defer (void)cleanup_temp_dir();
    int? status = fuzz_run();
    if (catch status) {
        io::eprintn("FUZZ FAILED");
        return 1;
    }
    return status;
}

fn int? fuzz_run() {
    reset_temp_dir()!;
    Rng rng = { 0x5EED };
    if (run_mutations(&rng)! != 0) return 1;
    if (run_token_cases(&rng)! != 0) return 1;
    if (run_capacity_cases()! != 0) return 1;
    if (run_generated_cases()! != 0) return 1;
    io::printn("FUZZ OK (252 cases)");
    return 0;
}
