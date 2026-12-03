module rza_tests;

import std::core::dstring;
import std::io;
import std::io::path;

enum ProcMismatch : char {
    NONE,
    VALID_EMISSION,
    VALID_COMPILATION,
    VALID_RUNTIME,
    INVALID_ACCEPTED,
    INVALID_STATUS,
    INVALID_DIAGNOSTIC,
    INVALID_ARTIFACT,
    HARNESS_ERROR,
}

struct ProcObservation {
    ProcMismatch mismatch;
    ProcExpectation expected;
}

alias ProcPredicate = fn bool(ProcCallWorld world);

fn bool procedure_report(ProcessResult result, bool report, String message) {
    if (!report) return false;
    io::eprintfn("procedure mismatch: %s", message);
    print_result(result);
    return false;
}

fn ProcMismatch? procedure_valid_matches(String path, String expected, bool report) {
    String generated = string::tformat("%s.c", path);
    String executable = string::tformat("%s.exe", path);
    ProcessResult emitted = run_simple({compiler_path(), path, "--emit-c", "-o", generated})!;
    if (emitted.status != 0 || emitted.stdout_text.len != 0 ||
            emitted.stderr_text.len != 0) {
        procedure_report(emitted, report, "valid procedure emission");
        return ProcMismatch.VALID_EMISSION;
    }
    ProcessResult compiled = compile_c(generated, executable)!;
    if (compiled.status != 0 || compiled.stderr_text.len != 0) {
        procedure_report(compiled, report, "valid procedure C compilation");
        return ProcMismatch.VALID_COMPILATION;
    }
    ProcessResult runtime = run_program({executable})!;
    if (runtime.status != 0 || normalize_lines(runtime.stdout_text) != expected ||
            runtime.stderr_text.len != 0) {
        procedure_report(runtime, report, "valid procedure exact runtime result");
        return ProcMismatch.VALID_RUNTIME;
    }
    return ProcMismatch.NONE;
}

fn ProcMismatch? procedure_invalid_matches(String path, ProcExpectation expected,
        bool report) {
    String generated = string::tformat("%s.c", path);
    ProcessResult result = run_simple({compiler_path(), path, "--emit-c", "-o", generated})!;
    if (result.status == 0) {
        procedure_report(result, report, "invalid procedure was accepted");
        return ProcMismatch.INVALID_ACCEPTED;
    }
    if (result.status != 1 || result.stdout_text.len != 0) {
        procedure_report(result, report, "invalid procedure status");
        return ProcMismatch.INVALID_STATUS;
    }
    String rule = string::tformat("[%s]", expected.rule);
    if (!result.stderr_text.contains("VIOLATION line ") ||
            !result.stderr_text.contains(rule) ||
            !result.stderr_text.contains(expected.diagnostic)) {
        procedure_report(result, report, "invalid procedure diagnostic class");
        return ProcMismatch.INVALID_DIAGNOSTIC;
    }
    Path output = path::tnew(generated)!;
    if (path::exists(output)) {
        procedure_report(result, report, "invalid procedure emitted C");
        return ProcMismatch.INVALID_ARTIFACT;
    }
    return ProcMismatch.NONE;
}

fn ProcObservation? procedure_observe_world(ProcCallWorld world, String name, bool report) {
    String path = temp_path(name);
    write_file(path, procedure_source(&world))!;
    ProcExpectation expected = procedure_expectation(&world);
    ProcMismatch mismatch = expected.valid ?
        procedure_valid_matches(path, expected.output, report)! :
        procedure_invalid_matches(path, expected, report)!;
    return { mismatch, expected };
}

fn ProcObservation? procedure_observe_boundary(bool overflow, bool report) {
    String name = overflow ? "boundary-65.rza" : "boundary-64.rza";
    String path = temp_path(name);
    write_file(path, procedure_parameter_boundary_source(overflow))!;
    ProcExpectation expected = {
        .valid = !overflow,
        .mutation = overflow ? ProcMutation.PARAMETER_OVERFLOW : ProcMutation.NONE,
        .rule = "STRUCT",
        .diagnostic = overflow ? "procedure parameter capacity exceeded" : "",
        .output = overflow ? "" : "42",
    };
    ProcMismatch mismatch = overflow ?
        procedure_invalid_matches(path, expected, report)! :
        procedure_valid_matches(path, expected.output, report)!;
    return { mismatch, expected };
}

ProcMismatch procedure_target_mismatch;
ProcMutation procedure_target_mutation;
ulong procedure_target_seed;
ulong procedure_shrink_attempts;

fn bool procedure_real_failure(ProcCallWorld world) {
    if (world.seed != procedure_target_seed) return false;
    String name = string::tformat("procedure-shrink-%d.rza", procedure_shrink_attempts);
    procedure_shrink_attempts++;
    ProcObservation? observed = procedure_observe_world(world, name, false);
    if (catch observed) return procedure_target_mismatch == ProcMismatch.HARNESS_ERROR;
    return observed.expected.mutation == procedure_target_mutation &&
        observed.mismatch == procedure_target_mismatch;
}

fn bool procedure_uses_slot(ProcCallWorld* world, int proc, int slot) {
    ProcModelProcedure* procedure = &world.procs[proc];
    if (procedure.returns_value && procedure.return_slot == slot) return true;
    if (procedure.op != ProcModelOp.NONE &&
            (procedure.left == slot || procedure.right == slot)) return true;
    if (procedure.call >= 0) {
        for (int i = 0; i < world.procs[procedure.call].params; i++) {
            if (procedure.actuals[i] == slot) return true;
        }
    }
    return false;
}

fn bool procedure_can_remove_call(ProcCallWorld* world, int proc) {
    ProcModelProcedure* procedure = &world.procs[proc];
    if (procedure.call < 0 || procedure_mutation_on_call(world, proc)) return false;
    if (world.mutation == ProcMutation.MISSING_RESULT && proc == world.mutation_proc) {
        return false;
    }
    return !procedure_uses_slot(world, proc, 4);
}

fn bool procedure_can_remove_parameter(ProcCallWorld* world, int proc) {
    ProcModelProcedure* procedure = &world.procs[proc];
    if (procedure.params == 0) return false;
    if (world.mutation != ProcMutation.NONE && proc < 2) return false;
    return !procedure_formal_used(world, proc, procedure.params - 1);
}

fn ProcCallWorld procedure_shrink(ProcCallWorld world, ProcPredicate fails) {
    assert(fails(world));
    ProcCallWorld best = world;
    for (int round = 0; round < 8; round++) {
        bool changed = false;
        for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
            ProcCallWorld candidate = best;
            if (candidate.procs[proc].op != ProcModelOp.NONE &&
                    !procedure_uses_slot(&candidate, proc, 5)) {
                candidate.procs[proc].op = ProcModelOp.NONE;
                if (fails(candidate)) {
                    best = candidate;
                    changed = true;
                }
            }
            candidate = best;
            if (procedure_can_remove_call(&candidate, proc)) {
                candidate.procs[proc].call = -1;
                candidate.procs[proc].bind = false;
                if (fails(candidate)) {
                    best = candidate;
                    changed = true;
                }
            }
            candidate = best;
            if (procedure_can_remove_parameter(&candidate, proc)) {
                candidate.procs[proc].params--;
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

ulong procedure_synthetic_seed;

fn bool procedure_synthetic_failure(ProcCallWorld world) {
    return world.seed == procedure_synthetic_seed && world.procs[2].call >= 0;
}

fn int procedure_shrink_selftest() {
    ProcCallWorld world = procedure_valid_world(2);
    world.procs[1].call = 0;
    world.procs[2].call = 1;
    for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
        world.procs[proc].return_slot = 3;
        world.procs[proc].op = ProcModelOp.ADD;
        world.procs[proc].left = 0;
        world.procs[proc].right = 1;
    }
    procedure_synthetic_seed = world.seed;
    ProcCallWorld reduced = procedure_shrink(world, &procedure_synthetic_failure);
    if (!expect(reduced.seed == world.seed && reduced.procs[2].call == 1,
            "procedure shrink preserves mismatch class and seed")) return 1;
    for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
        if (!expect(reduced.procs[proc].op == ProcModelOp.NONE,
                "procedure shrink removes irrelevant operations")) return 1;
    }
    return 0;
}

fn int? procedure_harness_selftest() {
    ProcCallWorld world = procedure_valid_world(7);
    String path = temp_path("procedure-flipped-valid.rza");
    write_file(path, procedure_source(&world))!;
    String expected = procedure_expected_output(&world);
    if (!expect(procedure_valid_matches(path, expected, true)! == ProcMismatch.NONE,
            "procedure selftest valid fixture matches before flipping")) return 1;
    DString flipped = dstring::temp(expected);
    if (flipped.len() > 0) flipped.append("\n");
    flipped.append("-1");
    ProcMismatch mismatch = procedure_valid_matches(path, flipped.str_view(), false)!;
    if (!expect(mismatch == ProcMismatch.VALID_RUNTIME,
            "procedure harness detects a flipped valid expectation")) return 1;
    ProcCallWorld invalid = procedure_invalid_world(3);
    path = temp_path("procedure-flipped-invalid.rza");
    write_file(path, procedure_source(&invalid))!;
    ProcExpectation bad = procedure_expectation(&invalid);
    if (!expect(procedure_invalid_matches(path, bad, false)! == ProcMismatch.NONE,
            "procedure selftest invalid fixture matches before flipping")) return 1;
    bad.diagnostic = "unknown value deliberately_wrong";
    mismatch = procedure_invalid_matches(path, bad, false)!;
    if (!expect(mismatch == ProcMismatch.INVALID_DIAGNOSTIC,
            "procedure harness detects a flipped invalid expectation")) return 1;
    return 0;
}

fn int? procedure_shrink_failure(ProcCallWorld world, ProcObservation observed) {
    procedure_target_seed = world.seed;
    procedure_target_mutation = observed.expected.mutation;
    procedure_target_mismatch = observed.mismatch;
    ProcCallWorld reduced = procedure_shrink(world, &procedure_real_failure);
    io::eprintfn("procedure mismatch class=%d mutation=%d seed=%d",
        (int)observed.mismatch, (int)observed.expected.mutation, reduced.seed);
    io::eprintn(procedure_source(&reduced));
    return 1;
}

fn int? procedure_run_world(ProcCallWorld world, String name) {
    procedure_coverage_record(&world);
    ProcObservation observed = procedure_observe_world(world, name, true)!;
    if (observed.mismatch == ProcMismatch.NONE) return 0;
    return procedure_shrink_failure(world, observed);
}

fn int? procedure_run_boundary(bool overflow) {
    procedure_coverage_boundary(overflow);
    ProcObservation observed = procedure_observe_boundary(overflow, true)!;
    if (observed.mismatch == ProcMismatch.NONE) return 0;
    io::eprintfn("procedure parameter boundary mismatch overflow=%s", overflow ? "yes" : "no");
    io::eprintn(procedure_parameter_boundary_source(overflow));
    return 1;
}

fn int? procedure_fuzz_run() {
    reset_temp_dir()!;
    if (procedure_call_model_selftest() != 0) return 1;
    if (procedure_shrink_selftest() != 0) return 1;
    if (procedure_harness_selftest()! != 0) return 1;
    procedure_coverage_reset();
    if (procedure_run_boundary(false)! != 0) return 1;
    if (procedure_run_boundary(true)! != 0) return 1;
    for (ulong seed = 1; seed < 64; seed++) {
        ProcCallWorld valid = procedure_valid_world(seed);
        if (procedure_run_world(valid, string::tformat("valid-%d.rza", seed))! != 0) return 1;
        ProcCallWorld invalid = procedure_invalid_world(seed);
        if (procedure_run_world(invalid, string::tformat("invalid-%d.rza", seed))! != 0) {
            return 1;
        }
    }
    if (!procedure_coverage_ok()) return 1;
    procedure_coverage_print();
    io::printn("PROCEDURE_FUZZ OK (128 semantic programs: 64 valid + 64 invalid)");
    io::printfn("PROCEDURE_FUZZ_DIAGNOSTICS shrink_attempts=%d", procedure_shrink_attempts);
    return 0;
}

fn int procedure_call_fuzz_main() {
    defer (void)cleanup_temp_dir();
    int? status = procedure_fuzz_run();
    if (catch status) {
        io::eprintn("PROCEDURE_FUZZ FAILED");
        return 1;
    }
    return status;
}
