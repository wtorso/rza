module rza_tests;

import std::core::dstring;
import std::io;

const int PROC_MODEL_COUNT = 3;
const int PROC_MODEL_PARAM_MAX = 3;

enum ProcModelOp : char {
    NONE,
    ADD,
    SUB,
    XOR,
}

enum ProcMutation : char {
    NONE,
    ARITY_FEW,
    ARITY_MANY,
    UNKNOWN_ACTUAL,
    COMPTIME_ACTUAL,
    NONDOMINATING_ACTUAL,
    NONDOMINATING_RESULT,
    NONDOMINATING_RETURN,
    TOP_RETURN_VALUE,
    IMMEDIATE_RETURN,
    MISSING_RESULT,
    PARAMETER_OVERFLOW,
}

struct ProcModelProcedure {
    int params;
    int call;
    bool bind;
    int[PROC_MODEL_PARAM_MAX] actuals;
    ProcModelOp op;
    int left;
    int right;
    bool join;
    bool returns_value;
    int return_slot;
}

struct ProcCallWorld {
    ulong seed;
    ProcModelProcedure[PROC_MODEL_COUNT] procs;
    bool top_bind;
    ProcMutation mutation;
    int mutation_proc;
}

struct ProcExpectation {
    bool valid;
    ProcMutation mutation;
    String rule;
    String diagnostic;
    String output;
}

enum ProcValidFeature : char {
    REPEATED_ACTUALS,
    UNUSED_FORMALS,
    CALL_CHAIN,
    RESULT_DISCARD,
    BLOCK_JOIN,
    BOUND_RESULT,
    NESTED_CALL,
    VOID_RETURN,
    VALUE_RETURN,
    PARAMS_0,
    PARAMS_1,
    PARAMS_2,
    PARAMS_3,
    OP_NONE,
    OP_ADD,
    OP_SUB,
    OP_XOR,
    PARAMETER_64,
}

const ulong PROC_VALID_MASK_ALL = (1u << 18) - 1;
const ulong PROC_INVALID_MASK_ALL = (1u << 12) - 2;

struct ProcCoverage {
    ulong valid_mask;
    ulong invalid_mask;
    int valid;
    int invalid;
}

ProcCoverage procedure_coverage;

fn ProcCallWorld procedure_empty_world(ulong seed) {
    ProcCallWorld world = { .seed = seed, .mutation_proc = -1 };
    for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
        world.procs[proc].call = -1;
        world.procs[proc].return_slot = 3;
    }
    return world;
}

fn long procedure_base_value(ulong seed, int proc) {
    return (long)(seed % 17) + (long)proc * 5 + 7;
}

fn long procedure_top_value(ulong seed, int index) {
    return (long)(seed * (ulong)(index + 1) + (ulong)(index + 2));
}

fn int procedure_choose_slot(ProcModelProcedure* procedure, ulong key, bool result) {
    bool operation = result && procedure.op != ProcModelOp.NONE;
    int count = procedure.params + 1 + (procedure.bind ? 1 : 0) + (operation ? 1 : 0);
    int choice = (int)(key % (ulong)count);
    if (choice < procedure.params) return choice;
    choice -= procedure.params;
    if (choice == 0) return 3;
    choice--;
    if (procedure.bind) {
        if (choice == 0) return 4;
        choice--;
    }
    assert(operation && choice == 0);
    return 5;
}

fn void procedure_randomize_procedure(ProcCallWorld* world, int proc) {
    ProcModelProcedure* procedure = &world.procs[proc];
    ulong key = world.seed + (ulong)(proc * 7);
    procedure.params = (int)(key % 4);
    procedure.returns_value = proc == 2 || key % 4 != 0;
    procedure.op = (ProcModelOp)(key % 4);
    procedure.join = procedure.returns_value && key % 3 == 0;
    if (proc > 0 && key % 3 != 0) {
        procedure.call = proc - 1;
        procedure.bind = world.procs[proc - 1].returns_value && key % 2 == 0;
    }
    procedure.left = procedure_choose_slot(procedure, key + 1, false);
    procedure.right = procedure_choose_slot(procedure, key + 2, false);
    procedure.return_slot = procedure_choose_slot(procedure, key + 3, true);
    if (procedure.call >= 0) {
        for (int i = 0; i < world.procs[procedure.call].params; i++) {
            int choice = (int)((key + (ulong)i) % (ulong)(procedure.params + 1));
            procedure.actuals[i] = choice == procedure.params ? 3 : choice;
        }
    }
}

fn ProcCallWorld procedure_valid_world(ulong seed) {
    ProcCallWorld world = procedure_empty_world(seed);
    for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
        procedure_randomize_procedure(&world, proc);
    }
    world.top_bind = world.procs[2].returns_value && seed % 5 != 0;
    switch (seed % 8) {
        case 0:
            world.procs[1].call = 0;
            world.procs[1].params = 3;
            world.procs[0].params = 3;
            for (int i = 0; i < 3; i++) world.procs[1].actuals[i] = 0;
        case 1:
            world.procs[0].params = 3;
            world.procs[0].op = ProcModelOp.NONE;
            world.procs[0].return_slot = 3;
        case 2:
            world.procs[1].call = 0;
            world.procs[2].call = 1;
        case 3:
            world.procs[0].returns_value = true;
            world.procs[1].call = 0;
            world.procs[1].bind = false;
        case 4:
            world.procs[2].join = true;
        case 5:
            world.procs[0].params = 0;
            world.procs[1].params = 0;
            world.procs[2].params = 0;
        case 6:
            world.procs[1].call = 0;
            world.procs[0].returns_value = true;
            world.procs[1].bind = true;
        default:
            world.top_bind = true;
    }
    procedure_normalize_world(&world);
    return world;
}

fn void procedure_normalize_world(ProcCallWorld* world) {
    for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
        ProcModelProcedure* procedure = &world.procs[proc];
        ulong key = world.seed + (ulong)(proc * 7);
        procedure.left = procedure_choose_slot(procedure, key + 1, false);
        procedure.right = procedure_choose_slot(procedure, key + 2, false);
        procedure.return_slot = procedure_choose_slot(procedure, key + 3, true);
        if (procedure.call >= 0) {
            for (int i = 0; i < world.procs[procedure.call].params; i++) {
                int choice = (int)((key + (ulong)i) % (ulong)(procedure.params + 1));
                procedure.actuals[i] = choice == procedure.params ? 3 : choice;
            }
        }
    }
}

fn ProcCallWorld procedure_invalid_world(ulong seed) {
    ProcCallWorld world = procedure_valid_world(seed);
    world.mutation = (ProcMutation)(seed % 10 + 1);
    world.mutation_proc = 1;
    world.procs[1].call = 0;
    world.procs[1].params = 3;
    switch (world.mutation) {
        case ProcMutation.ARITY_FEW:
            world.procs[0].params = 2;
        case ProcMutation.UNKNOWN_ACTUAL: case ProcMutation.COMPTIME_ACTUAL:
        case ProcMutation.NONDOMINATING_ACTUAL:
            if (world.procs[0].params == 0) world.procs[0].params = 1;
        case ProcMutation.NONDOMINATING_RESULT:
            world.procs[2].returns_value = true;
            world.top_bind = true;
        case ProcMutation.NONDOMINATING_RETURN:
            world.mutation_proc = 0;
            world.procs[0].returns_value = true;
        case ProcMutation.MISSING_RESULT:
            world.procs[0].returns_value = false;
            world.procs[1].bind = false;
        default: break;
    }
    procedure_normalize_world(&world);
    return world;
}

fn long procedure_execute(ProcCallWorld* world, int proc,
        long[PROC_MODEL_PARAM_MAX] actuals) {
    ProcModelProcedure* procedure = &world.procs[proc];
    long[6] values;
    for (int i = 0; i < procedure.params; i++) values[i] = actuals[i];
    values[3] = procedure_base_value(world.seed, proc);
    if (procedure.call >= 0) {
        ProcModelProcedure* callee = &world.procs[procedure.call];
        long[PROC_MODEL_PARAM_MAX] nested;
        for (int i = 0; i < callee.params; i++) nested[i] = values[procedure.actuals[i]];
        long result = procedure_execute(world, procedure.call, nested);
        if (procedure.bind) values[4] = result;
    }
    switch (procedure.op) {
        case ProcModelOp.NONE: break;
        case ProcModelOp.ADD: values[5] = values[procedure.left] + values[procedure.right];
        case ProcModelOp.SUB: values[5] = values[procedure.left] - values[procedure.right];
        case ProcModelOp.XOR: values[5] = values[procedure.left] ^ values[procedure.right];
    }
    return values[procedure.return_slot];
}

fn String procedure_expected_output(ProcCallWorld* world) {
    if (!world.top_bind || !world.procs[2].returns_value) return "";
    long[PROC_MODEL_PARAM_MAX] actuals;
    for (int i = 0; i < PROC_MODEL_PARAM_MAX; i++) {
        actuals[i] = procedure_top_value(world.seed, i);
    }
    return string::tformat("%d", procedure_execute(world, 2, actuals));
}

fn ProcExpectation procedure_expectation(ProcCallWorld* world) {
    ProcExpectation expected = {
        .valid = world.mutation == ProcMutation.NONE,
        .mutation = world.mutation,
        .rule = "STRUCT",
    };
    if (expected.valid) {
        expected.output = procedure_expected_output(world);
        return expected;
    }
    switch (world.mutation) {
        case ProcMutation.ARITY_FEW:
            expected.diagnostic = string::tformat("call p0: got %d arguments, want 2",
                world.procs[0].params - 1);
        case ProcMutation.ARITY_MANY:
            expected.diagnostic = string::tformat("call p0: got %d arguments, want %d",
                world.procs[0].params + 1, world.procs[0].params);
        case ProcMutation.UNKNOWN_ACTUAL: expected.diagnostic = "unknown value missing";
        case ProcMutation.COMPTIME_ACTUAL:
            expected.diagnostic = "comptime value ACTUAL is not a runtime value";
        case ProcMutation.NONDOMINATING_ACTUAL:
            expected.rule = "SCOPE";
            expected.diagnostic = "value hidden is not defined on every path";
        case ProcMutation.NONDOMINATING_RESULT:
            expected.rule = "SCOPE";
            expected.diagnostic = "value answer is not defined on every path";
        case ProcMutation.NONDOMINATING_RETURN:
            expected.rule = "SCOPE";
            expected.diagnostic = "value hidden_return is not defined on every path";
        case ProcMutation.TOP_RETURN_VALUE:
            expected.diagnostic = "top-level ret cannot return a value";
        case ProcMutation.IMMEDIATE_RETURN: expected.diagnostic = "bad name 1";
        case ProcMutation.MISSING_RESULT:
            expected.diagnostic = "procedure p0 has no value result";
        case ProcMutation.PARAMETER_OVERFLOW:
            expected.diagnostic = "procedure parameter capacity exceeded";
        default: unreachable();
    }
    return expected;
}

fn String procedure_slot_name(int slot) {
    String[] names = { "a0", "a1", "a2", "base", "nested", "calc" };
    assert(slot >= 0 && slot < names.len);
    return names[slot];
}

fn String procedure_op_name(ProcModelOp op) {
    switch (op) {
        case ProcModelOp.ADD: return "add";
        case ProcModelOp.SUB: return "sub";
        case ProcModelOp.XOR: return "xor";
        default: unreachable();
    }
}

fn bool procedure_mutation_on_call(ProcCallWorld* world, int proc) {
    if (proc != world.mutation_proc) return false;
    return world.mutation == ProcMutation.ARITY_FEW ||
        world.mutation == ProcMutation.ARITY_MANY ||
        world.mutation == ProcMutation.UNKNOWN_ACTUAL ||
        world.mutation == ProcMutation.COMPTIME_ACTUAL ||
        world.mutation == ProcMutation.NONDOMINATING_ACTUAL;
}

fn void procedure_emit_actual(DString* source, ProcCallWorld* world, int proc,
        int index, bool top) {
    if (top) {
        source.appendf("input%d", index);
        return;
    }
    if (procedure_mutation_on_call(world, proc) && index == 0) {
        if (world.mutation == ProcMutation.UNKNOWN_ACTUAL) {
            source.append("missing");
            return;
        }
        if (world.mutation == ProcMutation.COMPTIME_ACTUAL) {
            source.append("ACTUAL");
            return;
        }
        if (world.mutation == ProcMutation.NONDOMINATING_ACTUAL) {
            source.append("hidden");
            return;
        }
    }
    source.append(procedure_slot_name(world.procs[proc].actuals[index]));
}

fn void procedure_emit_call(DString* source, ProcCallWorld* world, int proc, bool top) {
    ProcModelProcedure* procedure = top ? &world.procs[2] : &world.procs[proc];
    int target = top ? 2 : procedure.call;
    int callee_proc = target;
    ProcModelProcedure* callee = &world.procs[callee_proc];
    bool bind = top ? world.top_bind : procedure.bind;
    if (!top && world.mutation == ProcMutation.MISSING_RESULT &&
            proc == world.mutation_proc) {
        bind = true;
    }
    source.append(top ? "call " : "    call ");
    if (bind) source.append(top ? "answer, " : "nested, ");
    source.appendf("p%d(", target);
    int count = callee.params;
    if (procedure_mutation_on_call(world, proc)) {
        if (world.mutation == ProcMutation.ARITY_FEW) count--;
        if (world.mutation == ProcMutation.ARITY_MANY) count++;
    }
    for (int i = 0; i < count; i++) {
        if (i > 0) source.append(", ");
        int actual = i % 3;
        procedure_emit_actual(source, world, proc, actual, top);
    }
    source.append(")\n");
}

fn void procedure_emit_nondominating_actual(DString* source) {
    source.append("    mov flag, 0\n    brnz flag, actual_defined\n");
    source.append("    jmp actual_join\nactual_defined:\n    mov hidden, 42\n");
    source.append("actual_join:\n");
}

fn void procedure_emit_operation(DString* source, ProcModelProcedure* procedure) {
    if (procedure.op == ProcModelOp.NONE) return;
    source.appendf("    %s calc, %s, %s\n", procedure_op_name(procedure.op),
        procedure_slot_name(procedure.left), procedure_slot_name(procedure.right));
}

fn void procedure_emit_return(DString* source, ProcCallWorld* world, int proc) {
    ProcModelProcedure* procedure = &world.procs[proc];
    if (world.mutation == ProcMutation.NONDOMINATING_RETURN && proc == world.mutation_proc) {
        source.append("    mov return_flag, 0\n    brnz return_flag, return_defined\n");
        source.append("    jmp return_join\nreturn_defined:\n    mov hidden_return, 42\n");
        source.append("return_join:\n    ret hidden_return\n");
        return;
    }
    if (world.mutation == ProcMutation.IMMEDIATE_RETURN && proc == world.mutation_proc) {
        source.append("    ret 1\n");
        return;
    }
    if (!procedure.returns_value) {
        source.append("    ret\n");
        return;
    }
    String result = procedure_slot_name(procedure.return_slot);
    if (procedure.join) {
        source.append("    mov join_flag, 0\n    brnz join_flag, join_alternate\n");
        source.appendf("    jmp joined(%s)\njoin_alternate:\n", result);
        source.appendf("    jmp joined(%s)\njoined(joined_value):\n", result);
        result = "joined_value";
    }
    source.appendf("    ret %s\n", result);
}

fn void procedure_emit_proc(DString* source, ProcCallWorld* world, int proc) {
    ProcModelProcedure* procedure = &world.procs[proc];
    if (procedure.params == 0) {
        source.appendf("proc p%d:\n", proc);
    } else {
        source.appendf("proc p%d(", proc);
        for (int i = 0; i < procedure.params; i++) {
            source.appendf("%sa%d", i == 0 ? "" : ", ", i);
        }
        source.append("):\n");
    }
    source.appendf("    mov base, %d\n", procedure_base_value(world.seed, proc));
    if (procedure.call >= 0) {
        if (world.mutation == ProcMutation.COMPTIME_ACTUAL && proc == world.mutation_proc) {
            source.append("    comptime ACTUAL:i64 = 7\n");
        }
        if (world.mutation == ProcMutation.NONDOMINATING_ACTUAL &&
                proc == world.mutation_proc) {
            procedure_emit_nondominating_actual(source);
        }
        procedure_emit_call(source, world, proc, false);
    }
    procedure_emit_operation(source, procedure);
    procedure_emit_return(source, world, proc);
}

fn String procedure_source(ProcCallWorld* world) {
    DString source = dstring::temp();
    for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
        procedure_emit_proc(&source, world, proc);
    }
    for (int i = 0; i < PROC_MODEL_PARAM_MAX; i++) {
        source.appendf("mov input%d, %d\n", i, procedure_top_value(world.seed, i));
    }
    if (world.mutation == ProcMutation.NONDOMINATING_RESULT) {
        source.append("mov result_flag, 0\nbrnz result_flag, result_defined\n");
        source.append("jmp result_join\nresult_defined:\n");
        procedure_emit_call(&source, world, 2, true);
        source.append("result_join:\n");
    } else {
        procedure_emit_call(&source, world, 2, true);
    }
    if (world.top_bind && world.procs[2].returns_value) source.append("print answer\n");
    if (world.mutation == ProcMutation.TOP_RETURN_VALUE) {
        source.append("ret input0\n");
    } else {
        source.append("ret\n");
    }
    return source.str_view();
}

fn String procedure_parameter_boundary_source(bool overflow) {
    int count = overflow ? 65 : 64;
    DString source = dstring::temp("proc endpoints(");
    for (int i = 0; i < count; i++) source.appendf("%sp%d", i == 0 ? "" : ", ", i);
    source.append("):\n");
    if (overflow) {
        source.append("    ret\nret\n");
        return source.str_view();
    }
    source.append("    add result, p0, p63\n    ret result\n");
    source.append("mov left, 2\nmov right, 40\ncall answer, endpoints(");
    for (int i = 0; i < count; i++) {
        source.appendf("%s%s", i == 0 ? "" : ", ", i == 63 ? "right" : "left");
    }
    source.append(")\nprint answer\nret\n");
    return source.str_view();
}

fn bool procedure_formal_used(ProcCallWorld* world, int proc, int formal) {
    ProcModelProcedure* procedure = &world.procs[proc];
    if (procedure.return_slot == formal && procedure.returns_value) return true;
    if (procedure.op != ProcModelOp.NONE &&
            (procedure.left == formal || procedure.right == formal)) return true;
    if (procedure.call >= 0) {
        for (int i = 0; i < world.procs[procedure.call].params; i++) {
            if (procedure.actuals[i] == formal) return true;
        }
    }
    return false;
}

fn void procedure_record_valid_features(ProcCallWorld* world) {
    for (int proc = 0; proc < PROC_MODEL_COUNT; proc++) {
        ProcModelProcedure* procedure = &world.procs[proc];
        procedure_coverage.valid_mask |= (ulong)1 << (9 + procedure.params);
        procedure_coverage.valid_mask |= (ulong)1 << (13 + (int)procedure.op);
        if (procedure.join) {
            procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.BLOCK_JOIN;
        }
        if (procedure.returns_value) {
            procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.VALUE_RETURN;
        } else {
            procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.VOID_RETURN;
        }
        if (procedure.bind) {
            procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.BOUND_RESULT;
        }
        if (procedure.call >= 0) {
            procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.NESTED_CALL;
            if (world.procs[procedure.call].returns_value && !procedure.bind) {
                procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.RESULT_DISCARD;
            }
            for (int i = 0; i < world.procs[procedure.call].params; i++) {
                for (int j = i + 1; j < world.procs[procedure.call].params; j++) {
                    if (procedure.actuals[i] == procedure.actuals[j]) {
                        procedure_coverage.valid_mask |=
                            (ulong)1 << (int)ProcValidFeature.REPEATED_ACTUALS;
                    }
                }
            }
        }
        for (int formal = 0; formal < procedure.params; formal++) {
            if (!procedure_formal_used(world, proc, formal)) {
                procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.UNUSED_FORMALS;
            }
        }
    }
    if (world.procs[1].call == 0 && world.procs[2].call == 1) {
        procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.CALL_CHAIN;
    }
    if (world.top_bind) {
        procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.BOUND_RESULT;
    }
    if (!world.top_bind && world.procs[2].returns_value) {
        procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.RESULT_DISCARD;
    }
}

fn void procedure_coverage_reset() {
    procedure_coverage = {};
}

fn void procedure_coverage_record(ProcCallWorld* world) {
    if (world.mutation == ProcMutation.NONE) {
        procedure_coverage.valid++;
        procedure_record_valid_features(world);
        return;
    }
    procedure_coverage.invalid++;
    procedure_coverage.invalid_mask |= (ulong)1 << (int)world.mutation;
}

fn void procedure_coverage_boundary(bool overflow) {
    if (overflow) {
        procedure_coverage.invalid++;
        procedure_coverage.invalid_mask |= (ulong)1 << (int)ProcMutation.PARAMETER_OVERFLOW;
        return;
    }
    procedure_coverage.valid++;
    procedure_coverage.valid_mask |= (ulong)1 << (int)ProcValidFeature.PARAMETER_64;
}

fn bool procedure_coverage_ok() {
    if (!expect(procedure_coverage.valid == 64 && procedure_coverage.invalid == 64,
            "procedure fuzz needs exactly 64 valid and 64 invalid programs")) return false;
    if (!expect(procedure_coverage.valid_mask == PROC_VALID_MASK_ALL,
            "procedure valid coverage mask is not closed")) {
        io::eprintfn("valid mask=%x want=%x", procedure_coverage.valid_mask, PROC_VALID_MASK_ALL);
        return false;
    }
    if (!expect(procedure_coverage.invalid_mask == PROC_INVALID_MASK_ALL,
            "procedure invalid coverage mask is not closed")) {
        io::eprintfn("invalid mask=%x want=%x", procedure_coverage.invalid_mask,
            PROC_INVALID_MASK_ALL);
        return false;
    }
    return true;
}

fn void procedure_coverage_print() {
    io::printfn("PROCEDURE_COVERAGE valid=%d invalid=%d valid_mask=%x invalid_mask=%x",
        procedure_coverage.valid, procedure_coverage.invalid,
        procedure_coverage.valid_mask, procedure_coverage.invalid_mask);
}

fn int procedure_call_model_selftest() {
    ProcCallWorld world = procedure_empty_world(1);
    world.procs[0].params = 2;
    world.procs[0].returns_value = true;
    world.procs[0].op = ProcModelOp.ADD;
    world.procs[0].left = 0;
    world.procs[0].right = 1;
    world.procs[0].return_slot = 5;
    world.procs[1].params = 1;
    world.procs[1].call = 0;
    world.procs[1].bind = true;
    world.procs[1].returns_value = true;
    world.procs[1].return_slot = 4;
    world.procs[2].params = 1;
    world.procs[2].call = 1;
    world.procs[2].bind = true;
    world.procs[2].returns_value = true;
    world.procs[2].return_slot = 4;
    world.top_bind = true;
    long[3] first = { 3, 4, 0 };
    if (!expect(procedure_execute(&world, 0, first) == 7,
            "independent model known answer 3+4=7")) return 1;
    long[3] second = { 5, 0, 0 };
    if (!expect(procedure_execute(&world, 1, second) == 10,
            "independent nested repeated actual 5+5=10")) return 1;
    if (!expect(procedure_expected_output(&world) == "6",
            "independent top-level chain result 3+3=6")) return 1;
    ProcCallWorld join_world = procedure_empty_world(1);
    join_world.procs[2].returns_value = true;
    join_world.procs[2].join = true;
    join_world.top_bind = true;
    String join_source = procedure_source(&join_world);
    bool conditional = join_source.contains("    brnz join_flag, join_alternate\n");
    bool direct = join_source.contains("    jmp joined(base)\njoin_alternate:\n");
    bool alternate = join_source.contains(
        "join_alternate:\n    jmp joined(base)\njoined(joined_value):\n");
    if (!expect(conditional && direct && alternate,
            "generated join must have two predecessors")) return 1;
    ProcCallWorld invalid = procedure_invalid_world(0);
    ProcExpectation expected = procedure_expectation(&invalid);
    if (!expect(!expected.valid && expected.mutation == ProcMutation.ARITY_FEW &&
            expected.rule == "STRUCT" && expected.diagnostic.len > 0,
            "independent invalid mutation expectation")) return 1;
    return 0;
}
