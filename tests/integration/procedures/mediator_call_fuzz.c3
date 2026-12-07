module rza_tests;

import std::core::dstring;
import std::io;
import std::io::path;

enum MedFuzzMismatch : char {
    NONE,
    VALID_EMISSION,
    VALID_COMPILATION,
    VALID_STATUS,
    VALID_STDOUT,
    VALID_STDERR,
    INVALID_ACCEPTED,
    INVALID_STATUS,
    INVALID_STDOUT,
    INVALID_DIAGNOSTIC,
    INVALID_ARTIFACT,
}

struct MedFuzzObservation {
    MedFuzzMismatch mismatch;
    MedFuzzExpectation expected;
}

alias MedFuzzPredicate = fn bool(MedFuzzWorld world);

fn bool mediator_fuzz_report(ProcessResult result, bool report, String message) {
    if (!report) return false;
    io::eprintfn("mediator mismatch: %s", message);
    print_result(result);
    return false;
}

fn MedFuzzMismatch? mediator_fuzz_valid_matches(String path,
        MedFuzzExpectation expected, bool report) {
    String generated = string::tformat("%s.c", path);
    String executable = string::tformat("%s.exe", path);
    ProcessResult emitted = run_simple({compiler_path(), path, "--emit-c", "-o", generated})!;
    if (emitted.status != 0 || emitted.stdout_text.len != 0 ||
            emitted.stderr_text.len != 0) {
        mediator_fuzz_report(emitted, report, "valid mediator emission");
        return MedFuzzMismatch.VALID_EMISSION;
    }
    ProcessResult compiled = compile_c(generated, executable)!;
    if (compiled.status != 0 || compiled.stdout_text.len != 0 ||
            compiled.stderr_text.len != 0) {
        mediator_fuzz_report(compiled, report, "valid mediator zero-warning C compilation");
        return MedFuzzMismatch.VALID_COMPILATION;
    }
    ProcessResult runtime = run_program({executable})!;
    if (runtime.status != expected.status) {
        mediator_fuzz_report(runtime, report, "valid mediator exit status");
        return MedFuzzMismatch.VALID_STATUS;
    }
    if (normalize_lines(runtime.stdout_text) != expected.output) {
        mediator_fuzz_report(runtime, report, "valid mediator completed-write stdout");
        return MedFuzzMismatch.VALID_STDOUT;
    }
    if (normalize_lines(runtime.stderr_text) != expected.error) {
        mediator_fuzz_report(runtime, report, "valid mediator fault/abort stderr");
        return MedFuzzMismatch.VALID_STDERR;
    }
    return MedFuzzMismatch.NONE;
}

fn MedFuzzMismatch? mediator_fuzz_invalid_matches(String path,
        MedFuzzExpectation expected, bool report) {
    String generated = string::tformat("%s.c", path);
    String executable = string::tformat("%s.exe", path);
    ProcessResult result = run_simple({compiler_path(), path, "--emit-c", "-o", generated})!;
    if (result.status == 0) {
        mediator_fuzz_report(result, report, "invalid mediator program was accepted");
        return MedFuzzMismatch.INVALID_ACCEPTED;
    }
    if (result.status != 1) {
        mediator_fuzz_report(result, report, "invalid mediator exit status");
        return MedFuzzMismatch.INVALID_STATUS;
    }
    if (result.stdout_text.len != 0) {
        mediator_fuzz_report(result, report, "invalid mediator stdout");
        return MedFuzzMismatch.INVALID_STDOUT;
    }
    if (normalize_lines(result.stderr_text) != expected.error) {
        mediator_fuzz_report(result, report, "invalid mediator exact diagnostic");
        return MedFuzzMismatch.INVALID_DIAGNOSTIC;
    }
    Path output = path::tnew(generated)!;
    Path binary = path::tnew(executable)!;
    if (path::exists(output) || path::exists(binary)) {
        mediator_fuzz_report(result, report, "invalid mediator left an artifact");
        return MedFuzzMismatch.INVALID_ARTIFACT;
    }
    return MedFuzzMismatch.NONE;
}

fn MedFuzzObservation? mediator_fuzz_observe_world(MedFuzzWorld world,
        String name, bool report) {
    String path = temp_path(name);
    write_file(path, mediator_fuzz_source(&world))!;
    MedFuzzExpectation expected = mediator_fuzz_expectation(&world);
    MedFuzzMismatch mismatch = expected.valid ?
        mediator_fuzz_valid_matches(path, expected, report)! :
        mediator_fuzz_invalid_matches(path, expected, report)!;
    return { mismatch, expected };
}

MedFuzzMismatch mediator_fuzz_target_mismatch;
MedFuzzMutation mediator_fuzz_target_mutation;
ulong mediator_fuzz_target_seed;
ulong mediator_fuzz_shrink_attempts;

fn bool mediator_fuzz_real_failure(MedFuzzWorld world) {
    if (world.seed != mediator_fuzz_target_seed) return false;
    String name = string::tformat("mediator-shrink-%d.rza", mediator_fuzz_shrink_attempts);
    mediator_fuzz_shrink_attempts++;
    MedFuzzObservation? observed = mediator_fuzz_observe_world(world, name, false);
    if (catch observed) return false;
    return observed.expected.mutation == mediator_fuzz_target_mutation &&
        observed.mismatch == mediator_fuzz_target_mismatch;
}

fn bool mediator_fuzz_call_mutation(MedFuzzWorld* world) {
    return world.mutation != MedFuzzMutation.NONE;
}

fn MedFuzzWorld mediator_fuzz_shrink(MedFuzzWorld world, MedFuzzPredicate fails) {
    assert(fails(world));
    MedFuzzWorld best = world;
    for (int round = 0; round < 8; round++) {
        bool changed = false;
        for (int i = 0; i < 3; i++) {
            MedFuzzWorld candidate = best;
            if (candidate.calls[i] && !mediator_fuzz_call_mutation(&candidate)) {
                candidate.calls[i] = false;
                if (fails(candidate)) {
                    best = candidate;
                    changed = true;
                }
            }
        }
        for (int i = 0; i < 2; i++) {
            MedFuzzWorld candidate = best;
            if (candidate.view_enabled[i]) {
                candidate.view_enabled[i] = false;
                if (fails(candidate)) {
                    best = candidate;
                    changed = true;
                }
            }
        }
        for (int i = 0; i < MED_FUZZ_OPERATION_COUNT; i++) {
            MedFuzzWorld candidate = best;
            if (candidate.operations[i]) {
                candidate.operations[i] = false;
                if (fails(candidate)) {
                    best = candidate;
                    changed = true;
                }
            }
        }
        for (int proc = 0; proc < MED_FUZZ_PROC_COUNT; proc++) {
            MedFuzzWorld candidate = best;
            if (candidate.params[proc] > 0 && !mediator_fuzz_call_mutation(&candidate)) {
                candidate.params[proc]--;
                if (fails(candidate)) {
                    best = candidate;
                    changed = true;
                }
            }
        }
        if (!changed) break;
    }
    assert(best.seed == world.seed);
    assert(fails(best));
    return best;
}

ulong mediator_fuzz_synthetic_seed;

fn bool mediator_fuzz_synthetic_failure(MedFuzzWorld world) {
    return world.seed == mediator_fuzz_synthetic_seed && world.calls[0];
}

fn int mediator_fuzz_shrink_selftest() {
    MedFuzzWorld world = mediator_fuzz_valid_world(1);
    for (int i = 0; i < MED_FUZZ_OPERATION_COUNT; i++) world.operations[i] = true;
    mediator_fuzz_synthetic_seed = world.seed;
    MedFuzzWorld reduced = mediator_fuzz_shrink(world, &mediator_fuzz_synthetic_failure);
    bool preserved = reduced.seed == world.seed && reduced.calls[0] && !reduced.calls[1] &&
        !reduced.calls[2];
    if (!expect(preserved, "mediator shrink preserves seed and mismatch-causing call")) return 1;
    for (int i = 0; i < 2; i++) {
        if (!expect(!reduced.view_enabled[i], "mediator shrink removes views")) return 1;
    }
    for (int i = 0; i < MED_FUZZ_OPERATION_COUNT; i++) {
        if (!expect(!reduced.operations[i], "mediator shrink removes operations")) return 1;
    }
    return expect(reduced.params[0] < world.params[0] && reduced.params[1] < world.params[1] &&
        reduced.params[2] < world.params[2], "mediator shrink removes parameters") ? 0 : 1;
}

fn int? mediator_fuzz_harness_selftest() {
    MedFuzzWorld valid = mediator_fuzz_valid_world(0);
    String path = temp_path("mediator-flipped-valid.rza");
    write_file(path, mediator_fuzz_source(&valid))!;
    MedFuzzExpectation expected = mediator_fuzz_expectation(&valid);
    if (!expect(mediator_fuzz_valid_matches(path, expected, true)! == MedFuzzMismatch.NONE,
            "mediator selftest valid fixture matches before flipping")) return 1;
    DString flipped = dstring::temp(expected.output);
    if (flipped.len() > 0) flipped.append("\n");
    flipped.append("-1");
    expected.output = flipped.str_view();
    MedFuzzMismatch mismatch = mediator_fuzz_valid_matches(path, expected, false)!;
    if (!expect(mismatch == MedFuzzMismatch.VALID_STDOUT,
            "mediator harness detects flipped stdout")) return 1;
    MedFuzzWorld invalid = mediator_fuzz_invalid_world(0);
    path = temp_path("mediator-flipped-invalid.rza");
    write_file(path, mediator_fuzz_source(&invalid))!;
    expected = mediator_fuzz_expectation(&invalid);
    MedFuzzMismatch before = mediator_fuzz_invalid_matches(path, expected, false)!;
    if (!expect(before == MedFuzzMismatch.NONE,
            "mediator selftest invalid fixture matches before flipping")) return 1;
    expected.error = "VIOLATION line 999 [STRUCT]: deliberately wrong";
    mismatch = mediator_fuzz_invalid_matches(path, expected, false)!;
    return expect(mismatch == MedFuzzMismatch.INVALID_DIAGNOSTIC,
        "mediator harness detects flipped diagnostic") ? 0 : 1;
}

fn int? mediator_fuzz_shrink_failure(MedFuzzWorld world, MedFuzzObservation observed) {
    mediator_fuzz_target_seed = world.seed;
    mediator_fuzz_target_mutation = observed.expected.mutation;
    mediator_fuzz_target_mismatch = observed.mismatch;
    MedFuzzWorld reduced = mediator_fuzz_shrink(world, &mediator_fuzz_real_failure);
    io::eprintfn("mediator mismatch class=%d mutation=%d seed=%d attempts=%d",
        (int)observed.mismatch, (int)observed.expected.mutation, reduced.seed,
        mediator_fuzz_shrink_attempts);
    io::eprintn(mediator_fuzz_source(&reduced));
    return 1;
}

fn int? mediator_fuzz_run_world(MedFuzzWorld world, String name) {
    mediator_fuzz_coverage_record(&world);
    MedFuzzObservation observed = mediator_fuzz_observe_world(world, name, true)!;
    if (observed.mismatch == MedFuzzMismatch.NONE) return 0;
    return mediator_fuzz_shrink_failure(world, observed);
}

fn int? mediator_fuzz_run() {
    reset_temp_dir()!;
    if (mediator_fuzz_model_selftest() != 0) return 1;
    if (mediator_fuzz_shrink_selftest() != 0) return 1;
    if (mediator_fuzz_harness_selftest()! != 0) return 1;
    mediator_fuzz_coverage_reset();
    for (ulong seed = 0; seed < 64; seed++) {
        MedFuzzWorld valid = mediator_fuzz_valid_world(seed);
        String name = string::tformat("mediator-valid-%d.rza", seed);
        if (mediator_fuzz_run_world(valid, name)! != 0) return 1;
        MedFuzzWorld invalid = mediator_fuzz_invalid_world(seed);
        name = string::tformat("mediator-invalid-%d.rza", seed);
        if (mediator_fuzz_run_world(invalid, name)! != 0) return 1;
    }
    if (!mediator_fuzz_coverage_ok()) return 1;
    mediator_fuzz_coverage_print();
    io::printn("MEDIATOR_FUZZ OK (128 semantic programs: 64 valid + 64 invalid)");
    io::printfn("MEDIATOR_FUZZ_DIAGNOSTICS shrink_attempts=%d", mediator_fuzz_shrink_attempts);
    return 0;
}

fn int mediator_call_fuzz_main() {
    defer (void)cleanup_temp_dir();
    int? status = mediator_fuzz_run();
    if (catch status) {
        io::eprintn("MEDIATOR_FUZZ HARNESS ERROR");
        return 2;
    }
    return status;
}
