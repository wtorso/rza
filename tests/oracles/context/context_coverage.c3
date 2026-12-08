module rza_tests;

import std::io;

const ulong CONTEXT_FUZZ_VALID_MASK_ALL = ((ulong)1 << 17) - 1;
const ulong CONTEXT_FUZZ_INVALID_MASK_ALL = ((ulong)1 << 8) - 1;
const ulong CONTEXT_FUZZ_OPERATION_MASK_ALL = ((ulong)1 << 12) - 1 - ((ulong)1 << 10);

struct ContextFuzzCoverage {
    ulong valid_mask;
    ulong invalid_mask;
    ulong operation_mask;
    int valid;
    int invalid;
}

ContextFuzzCoverage context_fuzz_coverage;

fn void context_fuzz_coverage_reset() {
    context_fuzz_coverage = {};
}

fn void context_fuzz_coverage_record(ContextFuzzWorld* world) {
    for (int i = 0; i < world.count; i++) {
        int kind = (int)world.operations[i].kind;
        assert(kind >= 0 && kind < 12);
        context_fuzz_coverage.operation_mask |= (ulong)1 << kind;
    }
    if (world.valid) {
        context_fuzz_coverage.valid++;
        context_fuzz_coverage.valid_mask |= (ulong)1 << (int)world.scenario;
        return;
    }
    context_fuzz_coverage.invalid++;
    context_fuzz_coverage.invalid_mask |= (ulong)1 << (int)world.mutation;
}

fn bool context_fuzz_coverage_closed() {
    return context_fuzz_coverage.valid == 64 && context_fuzz_coverage.invalid == 64 &&
        context_fuzz_coverage.valid_mask == CONTEXT_FUZZ_VALID_MASK_ALL &&
        context_fuzz_coverage.invalid_mask == CONTEXT_FUZZ_INVALID_MASK_ALL &&
        context_fuzz_coverage.operation_mask == CONTEXT_FUZZ_OPERATION_MASK_ALL;
}

fn bool context_fuzz_coverage_ok() {
    bool counts = expect(context_fuzz_coverage.valid == 64 &&
        context_fuzz_coverage.invalid == 64,
        "context fuzz needs exactly 64 valid and 64 invalid sequences");
    bool valid = expect(context_fuzz_coverage.valid_mask == CONTEXT_FUZZ_VALID_MASK_ALL,
        "context valid coverage mask is not closed");
    bool invalid = expect(context_fuzz_coverage.invalid_mask == CONTEXT_FUZZ_INVALID_MASK_ALL,
        "context invalid coverage mask is not closed");
    bool operations = expect(
        context_fuzz_coverage.operation_mask == CONTEXT_FUZZ_OPERATION_MASK_ALL,
        "context operation coverage mask is not closed");
    if (!valid || !invalid || !operations) {
        io::eprintfn("context masks valid=%x/%x invalid=%x/%x operations=%x/%x",
            context_fuzz_coverage.valid_mask, CONTEXT_FUZZ_VALID_MASK_ALL,
            context_fuzz_coverage.invalid_mask, CONTEXT_FUZZ_INVALID_MASK_ALL,
            context_fuzz_coverage.operation_mask, CONTEXT_FUZZ_OPERATION_MASK_ALL);
    }
    return counts && valid && invalid && operations;
}

fn void context_fuzz_coverage_print() {
    io::printfn("CONTEXT_COVERAGE valid=%d invalid=%d valid_mask=%x invalid_mask=%x",
        context_fuzz_coverage.valid, context_fuzz_coverage.invalid,
        context_fuzz_coverage.valid_mask, context_fuzz_coverage.invalid_mask);
    io::printfn("CONTEXT_OPERATIONS mask=%x", context_fuzz_coverage.operation_mask);
    io::printfn("CONTEXT_PRODUCTION separate_tu=%d observations=public-abi",
        context_fuzz_coverage.valid + context_fuzz_coverage.invalid);
}

fn ContextModelOperationKind context_fuzz_coverage_kind(int seed) {
    int kind = seed % 11;
    return (ContextModelOperationKind)(kind >= 10 ? kind + 1 : kind);
}

fn int context_fuzz_coverage_selftest() {
    context_fuzz_coverage_reset();
    for (int seed = 0; seed < 64; seed++) {
        ContextFuzzWorld valid = {
            .valid = true,
            .scenario = (ContextFuzzValid)(seed % 17),
            .count = 1,
        };
        valid.operations[0].kind = context_fuzz_coverage_kind(seed);
        context_fuzz_coverage_record(&valid);
        ContextFuzzWorld invalid = {
            .valid = false,
            .mutation = (ContextFuzzInvalid)(seed % 8),
            .count = 1,
        };
        invalid.operations[0].kind = context_fuzz_coverage_kind(seed);
        context_fuzz_coverage_record(&invalid);
    }
    bool ok = expect(context_fuzz_coverage_closed(),
        "context closed masks reject incomplete scenario and operation coverage");
    context_fuzz_coverage_reset();
    return ok ? 0 : 1;
}
