module rza_tests;

import std::core::dstring;
import std::io;

const int CONTEXT_FUZZ_OPERATIONS_MAX = 16;

enum ContextFuzzValid : char {
    BOOT,
    BOOT_FAULT_RESET,
    EXPORT_FAULT_RETRY,
    EXPLICIT_AWAIT,
    FIFO,
    SEQUENTIAL_DRAINS,
    ASYNC_FAULT,
    ASYNC_ABORT,
    NESTED_AWAIT,
    ACTIVE_RESET,
    RESET_REUSE,
    STALE_GENERATION,
    DESCRIPTOR_CALL,
    CAPABILITY_NARROWING,
    AB_ISOLATION,
    GENERATION_EXHAUSTION,
    TERMINAL_EPOCH,
}

enum ContextFuzzInvalid : char {
    BOOT_TWICE,
    EXPORT_BEFORE_BOOT,
    AWAIT_BEFORE_BOOT,
    CROSS_CONTEXT,
    FORGED_DESCRIPTOR,
    RW_FROM_RO,
    STALE_EPOCH,
    OUT_EXHAUSTION,
}

enum ContextFuzzMismatch : char {
    NONE,
    RESULT,
    LIFECYCLE,
    EPOCH,
    GENERATION,
    QUEUE,
    WRITES,
    DESCRIPTOR,
    DIAGNOSTIC,
}

struct ContextFuzzWorld {
    ulong seed;
    bool valid;
    ContextFuzzValid scenario;
    ContextFuzzInvalid mutation;
    ContextFuzzMismatch mismatch;
    ContextModelOperation[CONTEXT_FUZZ_OPERATIONS_MAX] operations;
    int count;
    uint expected_code;
    ulong expected_completed;
    int injection_context;
    ulong epoch;
    uint next_generation;
    uint[2] out_generations;
}

alias ContextFuzzPredicate = fn bool(ContextFuzzWorld world);

fn ContextModelOperation context_fuzz_op(ContextModelOperationKind kind, int context) {
    return {
        .kind = kind,
        .context = context,
        .source = context,
        .layout = 0,
        .extent = 8,
        .capability = CONTEXT_MODEL_RW,
    };
}

fn ContextModelObservation context_fuzz_trace(ContextModelOperation[] operations) {
    ContextModel model;
    context_model_init(&model);
    return context_model_expectation(&model, operations);
}

fn bool context_model_rejected_boot_answer(ContextModel* model) {
    ContextModelOperation op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    ContextModelObservation observed = context_model_apply(model, op);
    bool ok = expect(observed.steps[0].code == CONTEXT_MODEL_ENTRY_STATE &&
        model.contexts[0].lifecycle == ContextModelLifecycle.BOOT_FAILED &&
        model.contexts[0].diagnostic.count == 1 &&
        model.contexts[0].next_generation == 3 && model.writes[0].count == 0,
        "BOOT_FAILED repeat is rejected without new work or diagnostics");
    op = context_fuzz_op(ContextModelOperationKind.RESET, 0);
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        model.contexts[0].lifecycle == ContextModelLifecycle.READY &&
        model.contexts[0].epoch == 1 && model.contexts[0].handler == 7 &&
        model.contexts[0].diagnostic.count == 0,
        "a real reset permits a fresh boot and clears the old diagnostic") && ok;
    return ok;
}

fn int context_model_lifecycle_answers() {
    ContextModel model;
    context_model_init(&model);
    bool ok = expect(model.contexts[0].lifecycle == ContextModelLifecycle.READY &&
        model.contexts[0].activity == ContextModelActivity.IDLE &&
        model.contexts[0].next_generation == 1 &&
        model.contexts[1].lifecycle == ContextModelLifecycle.READY,
        "context init is independently READY and IDLE");
    ContextModelOperation op = context_fuzz_op(ContextModelOperationKind.SET_HANDLER, 0);
    op.value = 7;
    ContextModelObservation observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        model.contexts[0].handler == 7, "context handler installation") && ok;

    op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    op.fault_code = CONTEXT_MODEL_ORDINARY_FAULT;
    op.line = 21;
    op.reentry = ContextModelReentry.RESET;
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_ORDINARY_FAULT &&
        observed.steps[0].nested_code == CONTEXT_MODEL_ENTRY_STATE &&
        observed.steps[0].nested_completed == 0 &&
        model.contexts[0].lifecycle == ContextModelLifecycle.BOOT_FAILED &&
        model.contexts[0].activity == ContextModelActivity.IDLE &&
        model.contexts[0].diagnostic.count == 1 &&
        model.contexts[0].diagnostic.fault_code == CONTEXT_MODEL_ORDINARY_FAULT &&
        model.contexts[0].diagnostic.line == 21 &&
        model.contexts[1].diagnostic.count == 0,
        "boot fault permits reset and active reset has ENTRY_STATE precedence") && ok;
    ok = context_model_rejected_boot_answer(&model) && ok;

    op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    op.enqueue = true;
    op.value = 11;
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        model.contexts[0].lifecycle == ContextModelLifecycle.BOOTED &&
        model.contexts[0].current_generation == 1 &&
        model.contexts[0].queue.count == 1 && model.writes[0].count == 0,
        "boot retry succeeds without draining its queued write") && ok;

    op = context_fuzz_op(ContextModelOperationKind.AWAIT, 0);
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        observed.steps[0].completed == 1 && model.writes[0].count == 1 &&
        model.writes[0].values[0] == 11 && model.contexts[0].queue.count == 0 &&
        model.contexts[0].out_generations[0] == 2,
        "explicit await completes exactly one abstract write") && ok;

    op = context_fuzz_op(ContextModelOperationKind.RESET, 0);
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        model.contexts[0].lifecycle == ContextModelLifecycle.READY &&
        model.contexts[0].epoch == 2 && model.contexts[0].handler == 7 &&
        model.contexts[0].next_generation == 5 && model.writes[0].count == 1,
        "reset starts an epoch, preserves handler and never rolls back writes") && ok;

    ok = context_model_exhaustion_answer(&model, op) && ok;
    return ok ? 0 : 1;
}

fn bool context_model_exhaustion_answer(ContextModel* model, ContextModelOperation op) {
    model.contexts[0].next_generation = CONTEXT_MODEL_GENERATION_MAX;
    op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    ContextModelObservation observed = context_model_apply(model, op);
    bool ok = expect(observed.steps[0].code == CONTEXT_MODEL_FRAME &&
        model.contexts[0].lifecycle == ContextModelLifecycle.BOOT_FAILED &&
        model.contexts[0].current_generation == 0 &&
        model.contexts[0].next_generation == CONTEXT_MODEL_GENERATION_MAX,
        "frame exhaustion never issues a live UINT32_MAX generation");
    op = context_fuzz_op(ContextModelOperationKind.AWAIT, 0);
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_ENTRY_STATE &&
        observed.steps[0].completed == 0,
        "frame exhaustion is not terminal epoch exhaustion") && ok;
    model.contexts[0].lifecycle = ContextModelLifecycle.EXHAUSTED;
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
        observed.steps[0].completed == 0 && model.contexts[0].queue.count == 0 &&
        model.contexts[0].activity == ContextModelActivity.IDLE,
        "EXHAUSTED await is terminal for the epoch and completes zero") && ok;
    op = context_fuzz_op(ContextModelOperationKind.RESET, 0);
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
        model.contexts[0].lifecycle == ContextModelLifecycle.EXHAUSTED,
        "EXHAUSTED reset cannot revive the context") && ok;
    return ok;
}

fn int context_model_fault_retry_answers() {
    ContextModel model;
    context_model_init(&model);
    ContextModelOperation op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.EXPORT, 0);
    op.fault_code = CONTEXT_MODEL_ORDINARY_FAULT;
    op.line = 34;
    ContextModelObservation observed = context_model_apply(&model, op);
    bool ok = expect(observed.steps[0].code == CONTEXT_MODEL_ORDINARY_FAULT &&
        model.contexts[0].lifecycle == ContextModelLifecycle.BOOTED &&
        model.contexts[0].activity == ContextModelActivity.IDLE,
        "ordinary export fault returns to idle BOOTED");
    op = context_fuzz_op(ContextModelOperationKind.EXPORT, 0);
    op.enqueue = true;
    op.value = 12;
    observed = context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.AWAIT, 0);
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        observed.steps[0].completed == 1 && model.writes[0].values[0] == 12 &&
        model.contexts[0].diagnostic.fault_code == CONTEXT_MODEL_ORDINARY_FAULT &&
        model.contexts[0].diagnostic.line == 34,
        "ordinary fault retry preserves its diagnostic without poisoning later calls") && ok;
    return ok ? 0 : 1;
}

fn void context_model_alias_fixture(ContextModel* model, uint left_root,
        uint right_root, uint callsite) {
    model.contexts[0].descriptors[0].root = left_root;
    model.contexts[0].descriptors[1].root = right_root;
    for (int slot = 0; slot < 2; slot++) {
        model.contexts[0].descriptors[slot].layout = 3;
        model.contexts[0].descriptors[slot].callsite = callsite;
    }
}

fn int context_model_descriptor_answers() {
    ContextModel model;
    context_model_init(&model);
    ContextModelOperation op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.ISSUE, 0);
    op.slot = 0;
    op.root = 10;
    op.callsite = 4;
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.NARROW_RO, 0);
    op.slot = 0;
    ContextModelObservation observed = context_model_apply(&model, op);
    bool ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        observed.steps[0].descriptor.capability == CONTEXT_MODEL_RO &&
        model.contexts[0].descriptors[0].capability == CONTEXT_MODEL_RW,
        "RO narrowing is pure and preserves the original descriptor");

    op = context_fuzz_op(ContextModelOperationKind.ISSUE, 0);
    op.slot = 1;
    op.root = 10;
    op.callsite = 4;
    op.capability = CONTEXT_MODEL_RO;
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.NARROW_RW, 0);
    op.slot = 1;
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_MEDIATOR_CONTRACT &&
        observed.steps[0].descriptor.capability == CONTEXT_MODEL_RO &&
        model.contexts[0].queue.count == 0 && model.writes[0].count == 0,
        "invalid RW narrowing is unchanged and has no hidden side effects") && ok;

    context_model_alias_fixture(&model, 10, 10, 4);
    op = context_fuzz_op(ContextModelOperationKind.ALIAS, 0);
    op.slot = 0;
    op.other_slot = 1;
    op.callsite = 4;
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].alias_result == ContextModelAlias.MUST_ALIAS,
        "equal roots at one callsite must alias") && ok;
    op = context_fuzz_op(ContextModelOperationKind.ISSUE, 0);
    op.slot = 0;
    op.root = 10;
    op.callsite = 5;
    (void)context_model_apply(&model, op);
    op.slot = 1;
    op.root = 20;
    (void)context_model_apply(&model, op);
    context_model_alias_fixture(&model, 10, 20, 5);
    op = context_fuzz_op(ContextModelOperationKind.ALIAS, 0);
    op.slot = 0;
    op.other_slot = 1;
    op.callsite = 5;
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].alias_result == ContextModelAlias.NO_ALIAS,
        "different roots at another callsite do not alias") && ok;
    op.callsite = 6;
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].alias_result == ContextModelAlias.MAY_ALIAS,
        "alias facts do not leak across callsites") && ok;

    ok = context_model_stale_descriptor_answers(&model, op) && ok;
    return ok ? 0 : 1;
}

fn bool context_model_stale_descriptor_answers(ContextModel* model, ContextModelOperation op) {
    model.contexts[0].descriptors[0].root = 1;
    model.contexts[0].descriptors[0].layout = 0;
    model.contexts[0].descriptors[0].callsite = 0;
    ContextModelDescriptor saved = model.contexts[0].descriptors[0];
    op = context_fuzz_op(ContextModelOperationKind.RESET, 0);
    (void)context_model_apply(model, op);
    op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    (void)context_model_apply(model, op);
    op = context_fuzz_op(ContextModelOperationKind.ISSUE, 0);
    op.slot = 0;
    op.root = saved.root;
    op.callsite = saved.callsite;
    (void)context_model_apply(model, op);
    ContextModelDescriptor current = model.contexts[0].descriptors[0];
    bool ok = expect(saved.metadata && current.metadata && current.epoch != saved.epoch &&
        current.generation == saved.generation && current.root == saved.root &&
        current.layout == saved.layout && current.extent == saved.extent &&
        current.capability == saved.capability && current.callsite == saved.callsite,
        "reset reissue repeats ABA fields only in a new epoch");
    op = context_fuzz_op(ContextModelOperationKind.DEREF, 0);
    op.has_saved_descriptor = true;
    op.saved_descriptor = saved;
    ContextModelObservation observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_MEDIATOR_CONTRACT &&
        !observed.steps[0].dereferenced && observed.steps[0].descriptor.metadata &&
        observed.steps[0].descriptor.epoch == saved.epoch &&
        observed.steps[0].descriptor.epoch != model.contexts[0].epoch,
        "public deref rejects a saved descriptor specifically for its old epoch") && ok;
    op = context_fuzz_op(ContextModelOperationKind.DEREF, 0);
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        observed.steps[0].dereferenced, "a descriptor issued in the new epoch is live") && ok;
    uint next = model.contexts[0].next_generation;
    op = context_fuzz_op(ContextModelOperationKind.DECAY, 0);
    (void)context_model_apply(model, op);
    op = context_fuzz_op(ContextModelOperationKind.DEREF, 0);
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_DEAD_MEDIATOR &&
        !observed.steps[0].dereferenced &&
        model.contexts[0].current_generation == CONTEXT_MODEL_GENERATION_MAX &&
        model.contexts[0].next_generation == next + 1,
        "decay is non-failing and leaves a terminal tombstone without wrapping") && ok;
    op = context_fuzz_op(ContextModelOperationKind.DEREF, 1);
    op.source = 0;
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_MEDIATOR_CONTRACT,
        "cross-context descriptors are metadata failures before liveness") && ok;
    op = context_fuzz_op(ContextModelOperationKind.DEREF, 0);
    op.forged = true;
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_MEDIATOR_CONTRACT,
        "forged descriptor metadata is rejected without a dereference") && ok;
    return ok;
}

fn int context_model_isolation_answers() {
    ContextModel model;
    context_model_init(&model);
    ContextModelOperation op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.BOOT, 1);
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.EXPORT, 0);
    op.enqueue = true;
    op.value = 41;
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.EXPORT, 1);
    op.enqueue = true;
    op.value = 73;
    (void)context_model_apply(&model, op);
    op = context_fuzz_op(ContextModelOperationKind.AWAIT, 0);
    ContextModelObservation observed = context_model_apply(&model, op);
    bool ok = expect(observed.steps[0].completed == 1 &&
        model.writes[0].values[0] == 41 && model.writes[1].count == 0 &&
        model.contexts[1].queue.count == 1,
        "A await neither drains nor publishes B work");
    op = context_fuzz_op(ContextModelOperationKind.EXPORT, 0);
    op.fault_code = CONTEXT_MODEL_ORDINARY_FAULT;
    op.line = 55;
    (void)context_model_apply(&model, op);
    ok = expect(model.contexts[0].diagnostic.fault_code == CONTEXT_MODEL_ORDINARY_FAULT &&
        model.contexts[1].diagnostic.count == 0 &&
        model.contexts[1].lifecycle == ContextModelLifecycle.BOOTED,
        "A diagnostics and faults do not mutate B") && ok;
    op = context_fuzz_op(ContextModelOperationKind.RESET, 0);
    (void)context_model_apply(&model, op);
    ok = expect(model.contexts[0].epoch == 1 && model.contexts[1].epoch == 0 &&
        model.contexts[1].queue.count == 1,
        "A reset preserves B lifecycle, epoch and queue") && ok;
    op = context_fuzz_op(ContextModelOperationKind.AWAIT, 1);
    observed = context_model_apply(&model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_OK &&
        observed.steps[0].completed == 1 && model.writes[1].values[0] == 73 &&
        model.writes[0].count == 1, "B later drains only its own abstract write") && ok;
    return ok ? 0 : 1;
}

fn int context_model_known_answers() {
    bool ok = context_model_lifecycle_answers() == 0;
    ok = (context_model_fault_retry_answers() == 0) && ok;
    ok = (context_model_descriptor_answers() == 0) && ok;
    ok = (context_model_isolation_answers() == 0) && ok;
    return ok ? 0 : 1;
}

fn int context_fuzz_flipped_selftest() {
    ContextModelOperation[3] operations;
    operations[0] = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    operations[1] = context_fuzz_op(ContextModelOperationKind.EXPORT, 0);
    operations[1].enqueue = true;
    operations[1].value = 42;
    operations[2] = context_fuzz_op(ContextModelOperationKind.AWAIT, 0);
    ContextModelObservation expected = context_fuzz_trace(operations[..]);
    ContextModelObservation observed = expected;
    bool ok = expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.NONE,
        "context comparator accepts an identical observation");
    observed.steps[2].code = CONTEXT_MODEL_ENTRY_STATE;
    ok = expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.RESULT,
        "context comparator detects a flipped result") && ok;
    observed = expected;
    observed.writes[0].values[0] = 43;
    ok = expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.WRITES,
        "context comparator detects a flipped completed write") && ok;
    observed = expected;
    observed.contexts[0].diagnostic.fault_code = CONTEXT_MODEL_ENTRY_STATE;
    ok = expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.DIAGNOSTIC,
        "context comparator detects a flipped diagnostic") && ok;
    observed = expected;
    observed.contexts[0].diagnostic.operation = CONTEXT_MODEL_DIAG_ARITHMETIC_OVERFLOW;
    ok = expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.DIAGNOSTIC,
        "context comparator detects a flipped diagnostic operation token") && ok;
    observed = expected;
    observed.steps[2].descriptor.capability = CONTEXT_MODEL_RW;
    ok = expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.DESCRIPTOR,
        "context comparator detects a flipped descriptor") && ok;
    return ok ? 0 : 1;
}

fn int context_fuzz_shrink_selftest() {
    ContextFuzzWorld world = {
        .seed = 0xC2,
        .valid = true,
        .mismatch = ContextFuzzMismatch.WRITES,
        .count = 4,
    };
    world.operations[0] = context_fuzz_op(ContextModelOperationKind.SET_HANDLER, 0);
    world.operations[1] = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    world.operations[2] = context_fuzz_op(ContextModelOperationKind.EXPORT, 0);
    world.operations[3] = context_fuzz_op(ContextModelOperationKind.AWAIT, 0);
    context_fuzz_synthetic_seed = world.seed;
    context_fuzz_synthetic_mismatch = world.mismatch;
    ContextFuzzWorld reduced = context_fuzz_shrink(world, &context_fuzz_synthetic_failure);
    bool ok = expect(reduced.seed == world.seed && reduced.mismatch == world.mismatch &&
        reduced.count == 1 &&
        reduced.operations[0].kind == ContextModelOperationKind.AWAIT,
        "context shrinking preserves seed and mismatch class");
    return ok ? 0 : 1;
}

fn int context_fuzz_sequential_drains_selftest() {
    for (ulong seed = 0; seed < 64; seed++) {
        ContextFuzzWorld world = context_fuzz_valid_world(seed);
        if (world.scenario != ContextFuzzValid.SEQUENTIAL_DRAINS) continue;
        bool shape = world.count == 6 &&
            world.operations[0].kind == ContextModelOperationKind.BOOT &&
            world.operations[1].kind == ContextModelOperationKind.EXPORT &&
            world.operations[2].kind == ContextModelOperationKind.EXPORT &&
            world.operations[3].kind == ContextModelOperationKind.AWAIT &&
            world.operations[4].kind == ContextModelOperationKind.EXPORT &&
            world.operations[5].kind == ContextModelOperationKind.AWAIT &&
            world.expected_completed == 1;
        if (!expect(shape, "sequential drains use only source-expressible operations")) return 1;
    }
    return 0;
}

fn int context_fuzz_capture_mutation_selftest() {
    ContextFuzzWorld world = context_fuzz_invalid_world(0);
    ContextModelObservation expected = context_fuzz_expectation(world);
    ContextModelObservation baseline = context_fuzz_observe(world);
    if (!expect(context_fuzz_compare(expected, baseline) == ContextFuzzMismatch.NONE,
            "capture mutation selftest needs a matching baseline")) return 1;
    ContextModelObservation flipped = baseline;
    flipped.contexts[0].queue.tasks[0].capture_valid = false;
    if (!expect(context_fuzz_compare(expected, flipped) == ContextFuzzMismatch.QUEUE,
            "flipped capture validity is detected")) return 1;
    context_adapter_capture_mutation = true;
    ContextModelObservation observed = context_fuzz_observe(world);
    context_adapter_capture_mutation = false;
    return expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.QUEUE,
        "altered real pending capture is observed as a QUEUE mismatch") ? 0 : 1;
}

fn ContextFuzzWorld context_fuzz_callback_swap_world() {
    ContextFuzzWorld world = {
        .seed = 0xC2C2,
        .valid = false,
        .mutation = ContextFuzzInvalid.BOOT_TWICE,
        .expected_code = CONTEXT_MODEL_ENTRY_STATE,
    };
    context_fuzz_add_boot(&world, 0);
    world.operations[0].enqueue = true;
    world.operations[0].value = 77;
    context_fuzz_add_enqueue(&world, 0, 77);
    context_fuzz_add_boot(&world, 0);
    return world;
}

fn int context_fuzz_callback_swap_selftest() {
    ContextFuzzWorld world = context_fuzz_callback_swap_world();
    ContextModelObservation expected = context_fuzz_expectation(world);
    ContextModelObservation baseline = context_fuzz_observe(world);
    if (!expect(context_fuzz_compare(expected, baseline) == ContextFuzzMismatch.NONE,
            "callback swap selftest needs a matching baseline")) return 1;
    ContextModelObservation flipped = baseline;
    flipped.contexts[0].queue.tasks[0].operation++;
    bool flipped_detected = context_fuzz_compare(expected, flipped) == ContextFuzzMismatch.QUEUE;
    context_adapter_swap_mutation = true;
    ContextModelObservation swapped = context_fuzz_observe(world);
    context_adapter_swap_mutation = false;
    bool swap_detected = context_fuzz_compare(expected, swapped) == ContextFuzzMismatch.QUEUE;
    if (flipped_detected && swap_detected) return 0;
    io::eprintfn("callback identity detection flipped=%d swap=%d",
        flipped_detected ? 1 : 0, swap_detected ? 1 : 0);
    return expect(false, "flipped operation and real callback swap are QUEUE mismatches") ? 0 : 1;
}

fn int context_fuzz_public_observation_selftest() {
    ContextFuzzWorld world = context_fuzz_valid_world(13);
    ContextModelObservation expected = context_fuzz_expectation(world);
    ContextModelObservation observed = context_fuzz_observe(world);
    if (!expect(context_fuzz_compare(expected, observed) == ContextFuzzMismatch.NONE,
            "public descriptor selftest needs a matching baseline")) return 1;
    ContextModelDescriptor descriptor = observed.contexts[0].descriptors[0];
    if (!expect(descriptor.root == 1 && descriptor.layout == 0 && descriptor.callsite == 0,
            "descriptor observations use actual public metadata, not seed fields")) return 1;
    for (ulong seed = 0; seed < 64; seed++) {
        world = context_fuzz_valid_world(seed);
        for (int i = 0; i < world.count; i++) {
            if (!expect(world.operations[i].kind != ContextModelOperationKind.ALIAS,
                    "callsite alias facts are excluded from production differential")) return 1;
        }
    }
    return 0;
}

fn int context_fuzz_msvc_shadow_selftest() {
    ContextAdapter adapter = { .world = context_fuzz_valid_world(0) };
    String host = context_adapter_host(&adapter, "context-production-0.h");
    bool named = host.contains("RezCellMed current_med =") &&
        host.contains("uint32_t current_generation =");
    return expect(named, "generated host uses role-specific local names for MSVC C4456") ? 0 : 1;
}

fn int context_fuzz_main() {
    defer (void)cleanup_temp_dir();
    if (catch reset_temp_dir()) return 2;
    if (context_model_known_answers() != 0) return 1;
    if (context_fuzz_msvc_shadow_selftest() != 0) return 1;
    if (context_fuzz_flipped_selftest() != 0) return 1;
    if (context_fuzz_shrink_selftest() != 0) return 1;
    if (context_fuzz_distinct_selftest() != 0) return 1;
    if (context_fuzz_coverage_selftest() != 0) return 1;
    if (context_fuzz_sequential_drains_selftest() != 0) return 1;
    if (context_fuzz_capture_mutation_selftest() != 0) return 1;
    if (context_fuzz_callback_swap_selftest() != 0) return 1;
    if (context_fuzz_public_observation_selftest() != 0) return 1;
    return context_fuzz_corpus();
}

fn bool context_fuzz_descriptor_equal(ContextModelDescriptor left,
        ContextModelDescriptor right) {
    return left.metadata == right.metadata && left.context == right.context &&
        left.epoch == right.epoch && left.generation == right.generation &&
        left.root == right.root && left.layout == right.layout &&
        left.extent == right.extent && left.capability == right.capability &&
        left.callsite == right.callsite;
}

fn bool context_fuzz_task_equal(ContextModelTask left, ContextModelTask right) {
    return left.operation == right.operation && left.value == right.value &&
        left.capture_valid == right.capture_valid;
}

fn ContextFuzzMismatch context_fuzz_compare_steps(ContextModelObservation expected,
        ContextModelObservation observed) {
    if (expected.count != observed.count) return ContextFuzzMismatch.RESULT;
    for (int i = 0; i < expected.count; i++) {
        ContextModelStep a = expected.steps[i];
        ContextModelStep b = observed.steps[i];
        if (a.code != b.code || a.line != b.line || a.completed != b.completed ||
                a.alias_result != b.alias_result || a.dereferenced != b.dereferenced ||
                a.nested_code != b.nested_code ||
                a.nested_completed != b.nested_completed) return ContextFuzzMismatch.RESULT;
        if (!context_fuzz_descriptor_equal(a.descriptor, b.descriptor)) {
            return ContextFuzzMismatch.DESCRIPTOR;
        }
    }
    return ContextFuzzMismatch.NONE;
}

fn ContextFuzzMismatch context_fuzz_compare_context(ContextModelContext expected,
        ContextModelContext observed) {
    if (expected.lifecycle != observed.lifecycle || expected.activity != observed.activity ||
            expected.frame_alive != observed.frame_alive) return ContextFuzzMismatch.LIFECYCLE;
    if (expected.epoch != observed.epoch) return ContextFuzzMismatch.EPOCH;
    if (expected.next_generation != observed.next_generation ||
            expected.current_generation != observed.current_generation ||
            expected.out_generations[0] != observed.out_generations[0] ||
            expected.out_generations[1] != observed.out_generations[1]) {
        return ContextFuzzMismatch.GENERATION;
    }
    if (expected.queue.head != observed.queue.head ||
            expected.queue.count != observed.queue.count) return ContextFuzzMismatch.QUEUE;
    for (int i = 0; i < CONTEXT_MODEL_QUEUE_MAX; i++) {
        if (!context_fuzz_task_equal(expected.queue.tasks[i], observed.queue.tasks[i])) {
            return ContextFuzzMismatch.QUEUE;
        }
    }
    for (int i = 0; i < CONTEXT_MODEL_DESCRIPTORS_MAX; i++) {
        if (!context_fuzz_descriptor_equal(expected.descriptors[i], observed.descriptors[i])) {
            return ContextFuzzMismatch.DESCRIPTOR;
        }
    }
    if (expected.handler != observed.handler ||
            expected.diagnostic.fault_code != observed.diagnostic.fault_code ||
            expected.diagnostic.line != observed.diagnostic.line ||
            expected.diagnostic.operation != observed.diagnostic.operation ||
            expected.diagnostic.count != observed.diagnostic.count) {
        return ContextFuzzMismatch.DIAGNOSTIC;
    }
    return ContextFuzzMismatch.NONE;
}

fn ContextFuzzMismatch context_fuzz_compare(ContextModelObservation expected,
        ContextModelObservation observed) {
    ContextFuzzMismatch mismatch = context_fuzz_compare_steps(expected, observed);
    if (mismatch != ContextFuzzMismatch.NONE) return mismatch;
    for (int i = 0; i < CONTEXT_MODEL_COUNT; i++) {
        mismatch = context_fuzz_compare_context(expected.contexts[i], observed.contexts[i]);
        if (mismatch != ContextFuzzMismatch.NONE) return mismatch;
        if (expected.writes[i].count != observed.writes[i].count) {
            return ContextFuzzMismatch.WRITES;
        }
        for (int j = 0; j < expected.writes[i].count; j++) {
            if (expected.writes[i].values[j] != observed.writes[i].values[j]) {
                return ContextFuzzMismatch.WRITES;
            }
        }
    }
    return ContextFuzzMismatch.NONE;
}

fn bool context_fuzz_has_await(ContextFuzzWorld world) {
    for (int i = 0; i < world.count; i++) {
        if (world.operations[i].kind == ContextModelOperationKind.AWAIT) return true;
    }
    return false;
}

fn void context_fuzz_remove(ContextFuzzWorld* world, int index) {
    for (int i = index; i + 1 < world.count; i++) {
        world.operations[i] = world.operations[i + 1];
    }
    world.count--;
    world.operations[world.count] = {};
    for (int i = 0; i < world.count; i++) world.operations[i].operation = i;
}

fn ContextFuzzWorld context_fuzz_shrink(ContextFuzzWorld world, ContextFuzzPredicate fails) {
    assert(fails(world));
    ContextFuzzWorld best = world;
    for (int round = 0; round < CONTEXT_FUZZ_OPERATIONS_MAX; round++) {
        bool changed = false;
        int index = 0;
        while (index < best.count) {
            ContextFuzzWorld candidate = best;
            context_fuzz_remove(&candidate, index);
            if (fails(candidate)) {
                best = candidate;
                changed = true;
            } else {
                index++;
            }
        }
        if (!changed) break;
    }
    assert(best.seed == world.seed);
    assert(best.mismatch == world.mismatch);
    assert(fails(best));
    return best;
}

ulong context_fuzz_synthetic_seed;
ContextFuzzMismatch context_fuzz_synthetic_mismatch;

fn bool context_fuzz_synthetic_failure(ContextFuzzWorld world) {
    return world.seed == context_fuzz_synthetic_seed &&
        world.mismatch == context_fuzz_synthetic_mismatch && context_fuzz_has_await(world);
}

fn void context_fuzz_add(ContextFuzzWorld* world, ContextModelOperation op) {
    assert(world.count < CONTEXT_FUZZ_OPERATIONS_MAX);
    op.operation = world.count;
    world.operations[world.count] = op;
    world.count++;
}

fn void context_fuzz_add_boot(ContextFuzzWorld* world, int context) {
    context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.BOOT, context));
}

fn void context_fuzz_add_enqueue(ContextFuzzWorld* world, int context, long value) {
    ContextModelOperation op = context_fuzz_op(ContextModelOperationKind.EXPORT, context);
    op.enqueue = true;
    op.value = value;
    context_fuzz_add(world, op);
}

fn void context_fuzz_add_await(ContextFuzzWorld* world, int context) {
    context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.AWAIT, context));
}

fn void context_fuzz_add_issue(ContextFuzzWorld* world, int slot, uint root,
        uint callsite, uint capability) {
    ContextModelOperation op = context_fuzz_op(ContextModelOperationKind.ISSUE, 0);
    op.slot = slot;
    op.root = root;
    op.callsite = callsite;
    op.capability = capability;
    context_fuzz_add(world, op);
}

fn void context_fuzz_valid_early(ContextFuzzWorld* world) {
    ContextModelOperation op;
    switch (world.scenario) {
        case ContextFuzzValid.BOOT:
            op = context_fuzz_op(ContextModelOperationKind.SET_HANDLER, 0);
            op.value = 9;
            context_fuzz_add(world, op);
            context_fuzz_add_boot(world, 0);
            context_fuzz_add(world,
                context_fuzz_op(ContextModelOperationKind.FRAME_ENTER, 0));
        case ContextFuzzValid.BOOT_FAULT_RESET:
            op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
            op.fault_code = CONTEXT_MODEL_ORDINARY_FAULT;
            op.line = 31;
            context_fuzz_add(world, op);
            context_fuzz_add_boot(world, 0);
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.RESET, 0));
            context_fuzz_add(world, op);
            world.expected_code = CONTEXT_MODEL_ORDINARY_FAULT;
        case ContextFuzzValid.EXPORT_FAULT_RETRY:
            context_fuzz_add_boot(world, 0);
            op = context_fuzz_op(ContextModelOperationKind.EXPORT, 0);
            op.fault_code = CONTEXT_MODEL_ORDINARY_FAULT;
            op.line = 32;
            context_fuzz_add(world, op);
            context_fuzz_add_enqueue(world, 0, 4);
        case ContextFuzzValid.EXPLICIT_AWAIT:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 10 + (long)(world.seed % 7));
            context_fuzz_add_await(world, 0);
            world.expected_completed = 1;
        case ContextFuzzValid.FIFO:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 11);
            context_fuzz_add_enqueue(world, 0, 22);
            context_fuzz_add_await(world, 0);
            world.expected_completed = 2;
        case ContextFuzzValid.SEQUENTIAL_DRAINS:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 5);
            context_fuzz_add_enqueue(world, 0, 6);
            context_fuzz_add_await(world, 0);
            context_fuzz_add_enqueue(world, 0, 7);
            context_fuzz_add_await(world, 0);
            world.expected_completed = 1;
        case ContextFuzzValid.ASYNC_FAULT:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 11);
            context_fuzz_add_enqueue(world, 0, 22);
            world.operations[2].task_fault = CONTEXT_MODEL_ORDINARY_FAULT;
            world.operations[2].line = 62;
            context_fuzz_add_enqueue(world, 0, 33);
            context_fuzz_add_await(world, 0);
            world.expected_code = CONTEXT_MODEL_ORDINARY_FAULT;
            world.expected_completed = 1;
        case ContextFuzzValid.ASYNC_ABORT:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 11);
            world.operations[1].abort = true;
            context_fuzz_add_enqueue(world, 0, 22);
            context_fuzz_add_await(world, 0);
            world.expected_completed = 1;
        default:
            unreachable();
    }
}

fn void context_fuzz_valid_reentry(ContextFuzzWorld* world) {
    ContextModelOperation op;
    switch (world.scenario) {
        case ContextFuzzValid.NESTED_AWAIT:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 17);
            world.operations[1].task_reentry = ContextModelReentry.AWAIT;
            context_fuzz_add_await(world, 0);
            world.expected_completed = 1;
        case ContextFuzzValid.ACTIVE_RESET:
            op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
            op.fault_code = CONTEXT_MODEL_ORDINARY_FAULT;
            op.line = 81;
            op.reentry = ContextModelReentry.RESET;
            context_fuzz_add(world, op);
            context_fuzz_add_boot(world, 0);
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.RESET, 0));
            context_fuzz_add(world, op);
            world.expected_code = CONTEXT_MODEL_ORDINARY_FAULT;
        case ContextFuzzValid.RESET_REUSE:
            op = context_fuzz_op(ContextModelOperationKind.SET_HANDLER, 0);
            op.value = 6;
            context_fuzz_add(world, op);
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 99);
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.RESET, 0));
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 7);
            context_fuzz_add_await(world, 0);
            world.expected_completed = 1;
        default:
            unreachable();
    }
}

fn void context_fuzz_valid_descriptors(ContextFuzzWorld* world) {
    ContextModelOperation op;
    switch (world.scenario) {
        case ContextFuzzValid.STALE_GENERATION:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_issue(world, 0, 10, 4, CONTEXT_MODEL_RW);
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.DECAY, 0));
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.DEREF, 0));
            world.expected_code = CONTEXT_MODEL_DEAD_MEDIATOR;
        case ContextFuzzValid.DESCRIPTOR_CALL:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_issue(world, 1, 10, 7, CONTEXT_MODEL_RW);
            op = context_fuzz_op(ContextModelOperationKind.NARROW_RW, 0);
            op.slot = 1;
            context_fuzz_add(world, op);
        case ContextFuzzValid.CAPABILITY_NARROWING:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_issue(world, 0, 10, 7, CONTEXT_MODEL_RW);
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.NARROW_RO, 0));
        default:
            unreachable();
    }
}

fn void context_fuzz_valid_isolation(ContextFuzzWorld* world) {
    ContextModelOperation op;
    switch (world.scenario) {
        case ContextFuzzValid.AB_ISOLATION:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_boot(world, 1);
            context_fuzz_add_enqueue(world, 0, 11);
            context_fuzz_add_enqueue(world, 1, 22);
            context_fuzz_add_await(world, 0);
            world.expected_completed = 1;
        case ContextFuzzValid.GENERATION_EXHAUSTION:
            world.next_generation = CONTEXT_MODEL_GENERATION_MAX;
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_await(world, 0);
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.RESET, 0));
            context_fuzz_add_boot(world, 0);
            world.expected_code = CONTEXT_MODEL_FRAME;
        case ContextFuzzValid.TERMINAL_EPOCH:
            int target = (int)(world.seed % 2);
            world.injection_context = target;
            world.epoch = CONTEXT_MODEL_EPOCH_MAX;
            op = context_fuzz_op(ContextModelOperationKind.SET_HANDLER, target);
            op.value = 7;
            context_fuzz_add(world, op);
            context_fuzz_add_boot(world, target);
            context_fuzz_add_boot(world, 1 - target);
            op = context_fuzz_op(ContextModelOperationKind.RESET, target);
            op.reentry = ContextModelReentry.RESET;
            context_fuzz_add(world, op);
            context_fuzz_add_await(world, target);
            context_fuzz_add_boot(world, target);
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.EXPORT, target));
            context_fuzz_add(world, context_fuzz_op(ContextModelOperationKind.RESET, target));
            world.expected_code = CONTEXT_MODEL_CONTEXT_EXHAUSTED;
        default:
            unreachable();
    }
}

fn ContextFuzzWorld context_fuzz_valid_world(ulong seed) {
    ContextFuzzWorld world = {
        .seed = seed,
        .valid = true,
        .scenario = (ContextFuzzValid)(seed % 17),
    };
    if (world.scenario <= ContextFuzzValid.ASYNC_ABORT) {
        context_fuzz_valid_early(&world);
    } else if (world.scenario <= ContextFuzzValid.ACTIVE_RESET) {
        context_fuzz_valid_reentry(&world);
    } else if (world.scenario <= ContextFuzzValid.CAPABILITY_NARROWING) {
        if (world.scenario == ContextFuzzValid.RESET_REUSE) {
            context_fuzz_valid_reentry(&world);
        } else {
            context_fuzz_valid_descriptors(&world);
        }
    } else {
        context_fuzz_valid_isolation(&world);
    }
    context_fuzz_vary_valid(&world);
    return world;
}

fn ContextFuzzWorld context_fuzz_invalid_world(ulong seed) {
    ContextFuzzWorld world = {
        .seed = seed,
        .valid = false,
        .mutation = (ContextFuzzInvalid)(seed % 8),
    };
    ContextModelOperation op;
    switch (world.mutation) {
        case ContextFuzzInvalid.BOOT_TWICE:
            context_fuzz_add_boot(&world, 0);
            context_fuzz_add_boot(&world, 0);
            world.expected_code = CONTEXT_MODEL_ENTRY_STATE;
        case ContextFuzzInvalid.EXPORT_BEFORE_BOOT:
            context_fuzz_add(&world, context_fuzz_op(ContextModelOperationKind.EXPORT, 0));
            world.expected_code = CONTEXT_MODEL_ENTRY_STATE;
        case ContextFuzzInvalid.AWAIT_BEFORE_BOOT:
            context_fuzz_add_await(&world, 0);
            world.expected_code = CONTEXT_MODEL_ENTRY_STATE;
        case ContextFuzzInvalid.CROSS_CONTEXT:
            context_fuzz_add_boot(&world, 0);
            context_fuzz_add_issue(&world, 0, 10, 4, CONTEXT_MODEL_RW);
            op = context_fuzz_op(ContextModelOperationKind.DEREF, 1);
            op.source = 0;
            context_fuzz_add(&world, op);
            world.expected_code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        case ContextFuzzInvalid.FORGED_DESCRIPTOR:
            context_fuzz_add_boot(&world, 0);
            context_fuzz_add_issue(&world, 0, 10, 4, CONTEXT_MODEL_RW);
            op = context_fuzz_op(ContextModelOperationKind.DEREF, 0);
            op.forged = true;
            context_fuzz_add(&world, op);
            world.expected_code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        case ContextFuzzInvalid.RW_FROM_RO:
            context_fuzz_add_boot(&world, 0);
            context_fuzz_add_issue(&world, 0, 10, 4, CONTEXT_MODEL_RO);
            context_fuzz_add(&world, context_fuzz_op(ContextModelOperationKind.NARROW_RW, 0));
            world.expected_code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        case ContextFuzzInvalid.STALE_EPOCH:
            context_fuzz_add_boot(&world, 0);
            context_fuzz_add_issue(&world, 0, 10, 4, CONTEXT_MODEL_RW);
            context_fuzz_add(&world, context_fuzz_op(ContextModelOperationKind.RESET, 0));
            context_fuzz_add_boot(&world, 0);
            context_fuzz_add_issue(&world, 0, 10, 4, CONTEXT_MODEL_RW);
            op = context_fuzz_op(ContextModelOperationKind.DEREF, 0);
            op.has_saved_descriptor = true;
            op.saved_descriptor = {
                .metadata = true, .context = 0, .epoch = 0, .generation = 1,
                .root = 1, .layout = 0, .extent = 8,
                .capability = CONTEXT_MODEL_RW, .callsite = 0,
            };
            context_fuzz_add(&world, op);
            world.expected_code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        case ContextFuzzInvalid.OUT_EXHAUSTION:
            world.out_generations = { CONTEXT_MODEL_GENERATION_MAX, 1 };
            context_fuzz_add_boot(&world, 0);
            context_fuzz_add_enqueue(&world, 0, 91);
            context_fuzz_add_await(&world, 0);
            world.expected_code = CONTEXT_MODEL_CONTEXT_EXHAUSTED;
    }
    context_fuzz_vary_invalid(&world);
    return world;
}

fn void context_fuzz_inject(ContextFuzzWorld world, ContextModel* model) {
    int context = world.injection_context;
    if (world.epoch != 0) model.contexts[context].epoch = world.epoch;
    if (world.next_generation != 0) {
        model.contexts[context].next_generation = world.next_generation;
    }
    for (int i = 0; i < 2; i++) {
        if (world.out_generations[i] != 0) {
            model.contexts[context].out_generations[i] = world.out_generations[i];
        }
    }
}

fn bool context_fuzz_child_frame(ContextFuzzWorld world) {
    for (int i = 0; i < world.count; i++) {
        ContextModelOperationKind kind = world.operations[i].kind;
        if (kind == ContextModelOperationKind.DECAY ||
                kind == ContextModelOperationKind.ISSUE ||
                kind == ContextModelOperationKind.NARROW_RO ||
                kind == ContextModelOperationKind.NARROW_RW ||
                kind == ContextModelOperationKind.DEREF ||
                kind == ContextModelOperationKind.ALIAS) return true;
    }
    return false;
}

fn ContextModelObservation context_fuzz_expectation(ContextFuzzWorld world) {
    ContextModel model;
    context_model_init(&model);
    model.child_frame = context_fuzz_child_frame(world);
    context_fuzz_inject(world, &model);
    return context_model_expectation(&model, world.operations[:world.count]);
}

fn ContextModelObservation context_fuzz_production_observe(ContextFuzzWorld world) {
    return context_adapter_observe(world);
}

fn ContextModelObservation context_fuzz_observe(ContextFuzzWorld world) {
    return context_fuzz_production_observe(world);
}

ContextFuzzMismatch context_fuzz_target_mismatch;
ulong context_fuzz_target_seed;
ulong context_fuzz_shrink_attempts;

fn bool context_fuzz_real_failure(ContextFuzzWorld world) {
    if (world.seed != context_fuzz_target_seed ||
            world.mismatch != context_fuzz_target_mismatch) return false;
    context_fuzz_shrink_attempts++;
    ContextModelObservation expected = context_fuzz_expectation(world);
    ContextModelObservation observed = context_fuzz_observe(world);
    return context_fuzz_compare(expected, observed) == context_fuzz_target_mismatch;
}

fn int context_fuzz_shrink_failure(ContextFuzzWorld world, ContextFuzzMismatch mismatch) {
    world.mismatch = mismatch;
    context_fuzz_target_seed = world.seed;
    context_fuzz_target_mismatch = mismatch;
    ContextFuzzWorld reduced = context_fuzz_shrink(world, &context_fuzz_real_failure);
    io::eprintfn("context mismatch class=%d seed=%d attempts=%d operations=%d",
        (int)mismatch, reduced.seed, context_fuzz_shrink_attempts, reduced.count);
    ContextModelObservation expected = context_fuzz_expectation(reduced);
    ContextModelObservation observed = context_fuzz_observe(reduced);
    for (int i = 0; i < reduced.count; i++) {
        ContextModelStep want = expected.steps[i];
        ContextModelStep got = observed.steps[i];
        io::eprintfn("context step=%d want=%d/%d/%d got=%d/%d/%d nested=%d/%d",
            i, want.code, want.line, want.completed, got.code, got.line, got.completed,
            got.nested_code);
    }
    for (int i = 0; i < CONTEXT_MODEL_COUNT; i++) {
        ContextModelContext want = expected.contexts[i];
        ContextModelContext got = observed.contexts[i];
        io::eprintfn("context state=%d want=%d/%d/%d/%d got=%d/%d/%d/%d", i,
            (int)want.lifecycle, (int)want.activity, want.epoch, want.next_generation,
            (int)got.lifecycle, (int)got.activity, got.epoch, got.next_generation);
        io::eprintfn("context generations=%d want=%d/%d/%d got=%d/%d/%d", i,
            want.current_generation, want.out_generations[0], want.out_generations[1],
            got.current_generation, got.out_generations[0], got.out_generations[1]);
    }
    return 1;
}

fn bool context_fuzz_invariants(ContextModelObservation observed) {
    for (int i = 0; i < CONTEXT_MODEL_COUNT; i++) {
        ContextModelContext context = observed.contexts[i];
        if (context.activity != ContextModelActivity.IDLE ||
                context.next_generation == 0 || context.queue.count > CONTEXT_MODEL_QUEUE_MAX ||
                observed.writes[i].count < 0 ||
                observed.writes[i].count > CONTEXT_MODEL_WRITE_MAX) return false;
        if (context.out_generations[0] == 0 || context.out_generations[1] == 0) return false;
    }
    return true;
}

fn int context_fuzz_run_world(ContextFuzzWorld world) {
    context_fuzz_coverage_record(&world);
    ContextModelObservation expected = context_fuzz_expectation(world);
    ContextModelObservation observed = context_fuzz_observe(world);
    ContextFuzzMismatch mismatch = context_fuzz_compare(expected, observed);
    if (mismatch != ContextFuzzMismatch.NONE) return context_fuzz_shrink_failure(world, mismatch);
    String label = world.valid ? "valid" : "invalid";
    if (!expect(observed.count == world.count && observed.count > 0 &&
            context_fuzz_invariants(observed),
            string::tformat("context %s sequence invariant seed=%d", label, world.seed))) {
        return 1;
    }
    ContextModelStep last = observed.steps[observed.count - 1];
    if (!expect(last.code == world.expected_code &&
            last.completed == world.expected_completed,
            string::tformat("context %s known answer seed=%d", label, world.seed))) {
        io::eprintfn("context result code=%d/%d completed=%d/%d", last.code,
            world.expected_code, last.completed, world.expected_completed);
        return 1;
    }
    if (world.valid && world.scenario == ContextFuzzValid.TERMINAL_EPOCH) {
        ContextModelContext terminal = observed.contexts[world.injection_context];
        ContextModelContext other = observed.contexts[1 - world.injection_context];
        bool boundary = observed.steps[3].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
            observed.steps[3].nested_code == CONTEXT_MODEL_ENTRY_STATE &&
            observed.steps[4].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
            observed.steps[4].completed == 0 &&
            observed.steps[5].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
            observed.steps[6].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
            observed.steps[7].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
            terminal.epoch == CONTEXT_MODEL_EPOCH_MAX &&
            terminal.diagnostic.count == 1 &&
            terminal.diagnostic.fault_code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
            terminal.diagnostic.line == 0 &&
            terminal.diagnostic.operation == CONTEXT_MODEL_DIAG_CONTEXT_RESET &&
            terminal.next_generation == 2 && terminal.out_generations[0] == 1 &&
            terminal.out_generations[1] == 1 &&
            terminal.handler == (uint)world.operations[0].value &&
            other.lifecycle == ContextModelLifecycle.BOOTED && other.epoch == 0 &&
            other.diagnostic.count == 0;
        if (!expect(boundary,
                "terminal epoch differential preserves exact boundary observations")) {
            return 1;
        }
    }
    if (!world.valid && world.mutation == ContextFuzzInvalid.OUT_EXHAUSTION) {
        ContextModelStep exhausted = observed.steps[1];
        if (!expect(exhausted.code == CONTEXT_MODEL_ASYNC_QUEUE && exhausted.line == 20 &&
                observed.contexts[0].queue.count == 0 && observed.writes[0].count == 0,
                "context OUT exhaustion is an enqueue-time ASYNC_QUEUE fault")) return 1;
    }
    if (!world.valid && world.mutation == ContextFuzzInvalid.STALE_EPOCH) {
        ContextModelDescriptor current = observed.contexts[0].descriptors[0];
        bool genuine = last.descriptor.metadata && current.metadata &&
            last.descriptor.epoch != current.epoch &&
            last.descriptor.generation == current.generation &&
            last.descriptor.root == current.root && last.descriptor.layout == current.layout &&
            last.descriptor.extent == current.extent &&
            last.descriptor.capability == current.capability &&
            last.descriptor.callsite == current.callsite;
        if (!expect(genuine, "context stale-epoch corpus uses saved ABA metadata")) return 1;
    }
    return 0;
}

fn int context_fuzz_corpus() {
    context_fuzz_coverage_reset();
    for (ulong seed = 0; seed < 64; seed++) {
        if (context_fuzz_run_world(context_fuzz_valid_world(seed)) != 0) return 1;
        if (context_fuzz_run_world(context_fuzz_invalid_world(seed)) != 0) return 1;
    }
    if (!context_fuzz_coverage_ok()) return 1;
    context_fuzz_coverage_print();
    io::printn("CONTEXT_FUZZ OK (128 generated-library sequences: 64 valid + 64 invalid)");
    io::printfn("CONTEXT_FUZZ_DIAGNOSTICS shrink_attempts=%d", context_fuzz_shrink_attempts);
    return 0;
}

fn bool context_fuzz_operation_equal(ContextModelOperation left,
        ContextModelOperation right) {
    if (left.kind != right.kind || left.context != right.context ||
            left.source != right.source || left.slot != right.slot ||
            left.other_slot != right.other_slot || left.root != right.root ||
            left.layout != right.layout || left.extent != right.extent ||
            left.capability != right.capability || left.callsite != right.callsite ||
            left.line != right.line || left.fault_code != right.fault_code ||
            left.task_fault != right.task_fault || left.out != right.out ||
            left.value != right.value || left.enqueue != right.enqueue ||
            left.abort != right.abort || left.forged != right.forged ||
            left.has_saved_descriptor != right.has_saved_descriptor ||
            left.reentry != right.reentry || left.task_reentry != right.task_reentry) {
        return false;
    }
    return context_fuzz_descriptor_equal(left.saved_descriptor, right.saved_descriptor);
}

fn bool context_fuzz_same_operations(ContextFuzzWorld left, ContextFuzzWorld right) {
    if (left.count != right.count) return false;
    for (int i = 0; i < left.count; i++) {
        if (!context_fuzz_operation_equal(left.operations[i], right.operations[i])) {
            return false;
        }
    }
    return true;
}

fn int context_fuzz_distinct_family(bool valid) {
    for (ulong seed = 0; seed < 64; seed++) {
        ContextFuzzWorld current = valid ? context_fuzz_valid_world(seed) :
            context_fuzz_invalid_world(seed);
        for (ulong previous = 0; previous < seed; previous++) {
            ContextFuzzWorld earlier = valid ? context_fuzz_valid_world(previous) :
                context_fuzz_invalid_world(previous);
            if (context_fuzz_same_operations(current, earlier)) {
                String label = valid ? "valid" : "invalid";
                (void)expect(false, string::tformat(
                    "context %s seeds %d and %d have identical operations",
                    label, previous, seed));
                return 1;
            }
        }
    }
    return 0;
}

fn int context_fuzz_distinct_selftest() {
    if (context_fuzz_distinct_family(true) != 0) return 1;
    return context_fuzz_distinct_family(false);
}

fn long context_fuzz_seed_value(ulong seed) {
    return 1000 + (long)seed;
}

fn void context_fuzz_vary_valid_early(ContextFuzzWorld* world) {
    long value = context_fuzz_seed_value(world.seed);
    uint seed = (uint)world.seed;
    switch (world.scenario) {
        case ContextFuzzValid.BOOT:
            world.operations[0].value = value;
        case ContextFuzzValid.BOOT_FAULT_RESET:
            world.operations[0].line = 100 + seed;
            world.operations[3].line = 100 + seed;
        case ContextFuzzValid.EXPORT_FAULT_RETRY:
            world.operations[1].line = 200 + seed;
            world.operations[2].value = value;
            world.operations[2].out = seed % 2;
        case ContextFuzzValid.EXPLICIT_AWAIT:
            world.operations[1].value = value;
            world.operations[1].out = seed % 2;
        case ContextFuzzValid.FIFO:
            world.operations[1].value = value * 2;
            world.operations[2].value = value * 2 + 1;
            world.operations[1].out = seed % 2;
            world.operations[2].out = (seed + 1) % 2;
        case ContextFuzzValid.SEQUENTIAL_DRAINS:
            world.operations[1].value = value;
            world.operations[2].value = value + 1;
            world.operations[4].value = value + 2;
            world.operations[1].out = seed % 2;
            world.operations[2].out = (seed + 1) % 2;
            world.operations[4].out = seed % 2;
        case ContextFuzzValid.ASYNC_FAULT:
            world.operations[1].value = value;
            world.operations[2].value = value + 1;
            world.operations[2].line = 300 + seed;
            world.operations[3].value = value + 2;
            world.operations[2].out = seed % 2;
        case ContextFuzzValid.ASYNC_ABORT:
            world.operations[1].value = value;
            world.operations[1].line = 20;
            world.operations[2].value = value + 1;
            world.operations[2].out = seed % 2;
        default:
            unreachable();
    }
}

fn void context_fuzz_vary_valid_late(ContextFuzzWorld* world) {
    long value = context_fuzz_seed_value(world.seed);
    uint seed = (uint)world.seed;
    switch (world.scenario) {
        case ContextFuzzValid.NESTED_AWAIT:
            world.operations[1].value = value;
            world.operations[1].out = seed % 2;
        case ContextFuzzValid.ACTIVE_RESET:
            world.operations[0].line = 400 + seed;
            world.operations[3].line = 400 + seed;
        case ContextFuzzValid.RESET_REUSE:
            world.operations[0].value = value;
            world.operations[2].value = value;
            world.operations[5].value = value + 1;
            world.operations[5].out = seed % 2;
        case ContextFuzzValid.STALE_GENERATION:
            world.operations[1].root = 10 + seed;
            world.operations[1].callsite = 4 + seed;
        case ContextFuzzValid.DESCRIPTOR_CALL:
            world.operations[1].root = 10 + seed;
            world.operations[1].callsite = 7 + seed;
        case ContextFuzzValid.CAPABILITY_NARROWING:
            world.operations[1].root = 10 + seed;
            world.operations[1].callsite = 7 + seed;
        case ContextFuzzValid.AB_ISOLATION:
            world.operations[2].value = value;
            world.operations[3].value = value + 1;
            world.operations[2].out = seed % 2;
            world.operations[3].out = (seed + 1) % 2;
        case ContextFuzzValid.GENERATION_EXHAUSTION:
            world.injection_context = (int)(seed % 2);
            for (int i = 0; i < world.count; i++) {
                world.operations[i].context = world.injection_context;
                world.operations[i].source = world.injection_context;
                world.operations[i].line = 500 + seed;
            }
        case ContextFuzzValid.TERMINAL_EPOCH:
            world.operations[0].value = 7 + (long)seed;
            world.expected_code = CONTEXT_MODEL_CONTEXT_EXHAUSTED;
        default:
            unreachable();
    }
}

fn void context_fuzz_vary_valid(ContextFuzzWorld* world) {
    if (world.scenario <= ContextFuzzValid.ASYNC_ABORT) {
        context_fuzz_vary_valid_early(world);
        return;
    }
    context_fuzz_vary_valid_late(world);
}

fn void context_fuzz_prepend(ContextFuzzWorld* world, ContextModelOperation op) {
    assert(world.count < CONTEXT_FUZZ_OPERATIONS_MAX);
    for (int i = world.count; i > 0; i--) world.operations[i] = world.operations[i - 1];
    world.operations[0] = op;
    world.count++;
    for (int i = 0; i < world.count; i++) world.operations[i].operation = i;
}

fn void context_fuzz_vary_invalid_early(ContextFuzzWorld* world) {
    long value = context_fuzz_seed_value(world.seed);
    uint seed = (uint)world.seed;
    switch (world.mutation) {
        case ContextFuzzInvalid.BOOT_TWICE:
            world.operations[0].enqueue = true;
            world.operations[0].value = value;
            world.operations[0].out = seed % 2;
        case ContextFuzzInvalid.EXPORT_BEFORE_BOOT:
            world.operations[0].enqueue = true;
            world.operations[0].value = value;
            world.operations[0].out = seed % 2;
        case ContextFuzzInvalid.AWAIT_BEFORE_BOOT:
            int context = (int)(seed % 2);
            ContextModelOperation op = context_fuzz_op(
                ContextModelOperationKind.SET_HANDLER, context);
            op.value = value;
            context_fuzz_prepend(world, op);
            world.operations[1].context = context;
            world.operations[1].source = context;
        case ContextFuzzInvalid.CROSS_CONTEXT:
            world.operations[1].root = 10 + seed;
            world.operations[1].callsite = 4 + seed;
            world.operations[1].capability = seed % 2 == 0 ?
                CONTEXT_MODEL_RO : CONTEXT_MODEL_RW;
        default:
            unreachable();
    }
}

fn void context_fuzz_vary_invalid_late(ContextFuzzWorld* world) {
    long value = context_fuzz_seed_value(world.seed);
    uint seed = (uint)world.seed;
    switch (world.mutation) {
        case ContextFuzzInvalid.FORGED_DESCRIPTOR:
        case ContextFuzzInvalid.RW_FROM_RO:
            world.operations[1].root = 10 + seed;
            world.operations[1].callsite = 4 + seed;
        case ContextFuzzInvalid.STALE_EPOCH:
            uint capability = seed % 2 == 0 ? CONTEXT_MODEL_RO : CONTEXT_MODEL_RW;
            world.operations[1].root = 10 + seed;
            world.operations[1].callsite = 4 + seed;
            world.operations[1].capability = capability;
            world.operations[4].root = 10 + seed;
            world.operations[4].callsite = 4 + seed;
            world.operations[4].capability = capability;
            world.operations[5].saved_descriptor.capability = capability;
        case ContextFuzzInvalid.OUT_EXHAUSTION:
            uint out = seed % 2;
            world.out_generations = { 1, 1 };
            world.out_generations[out] = CONTEXT_MODEL_GENERATION_MAX;
            world.operations[1].out = out;
            world.operations[1].value = value;
            world.operations[1].line = 20;
            world.expected_code = CONTEXT_MODEL_OK;
        default:
            unreachable();
    }
}

fn void context_fuzz_vary_invalid(ContextFuzzWorld* world) {
    if (world.mutation <= ContextFuzzInvalid.CROSS_CONTEXT) {
        context_fuzz_vary_invalid_early(world);
        return;
    }
    context_fuzz_vary_invalid_late(world);
}


const int CONTEXT_ADAPTER_CASCADES_MAX = 18;

struct ContextAdapterCascade {
    int operation;
    int sequence;
    uint out;
    uint initial;
}

struct ContextAdapter {
    ContextFuzzWorld world;
    int line;
    int cascade_count;
    bool mutate_capture;
    bool swap_callbacks;
    ContextAdapterCascade[CONTEXT_ADAPTER_CASCADES_MAX] cascades;
}

fn void context_adapter_src(ContextAdapter* adapter, DString* source, String text) {
    source.append(text);
    source.append("\n");
    adapter.line++;
}

fn void context_adapter_at(ContextAdapter* adapter, DString* source, int line, String text) {
    while (adapter.line < line - 1) context_adapter_src(adapter, source, ";");
    context_adapter_src(adapter, source, text);
}

fn bool context_adapter_kind(ContextFuzzWorld world, ContextModelOperationKind wanted) {
    for (int i = 0; i < world.count; i++) {
        if (world.operations[i].kind == wanted) return true;
    }
    return false;
}

fn bool context_adapter_abort(ContextFuzzWorld world) {
    for (int i = 0; i < world.count; i++) {
        if (world.operations[i].abort) return true;
    }
    return false;
}

fn int context_adapter_boot_fault(ContextFuzzWorld world) {
    for (int i = 0; i < world.count; i++) {
        if (world.operations[i].kind == ContextModelOperationKind.BOOT &&
                world.operations[i].fault_code != 0) return i;
    }
    return -1;
}

fn int context_adapter_task_await(ContextFuzzWorld world) {
    for (int i = 0; i < world.count; i++) {
        if (world.operations[i].task_reentry == ContextModelReentry.AWAIT) return i;
    }
    return -1;
}

fn void context_adapter_add_cascade(ContextAdapter* adapter, int operation, uint out) {
    assert(adapter.cascade_count < CONTEXT_ADAPTER_CASCADES_MAX);
    int index = adapter.cascade_count++;
    adapter.cascades[index] = {
        .operation = operation,
        .sequence = index + 1,
        .out = out,
        .initial = 1,
    };
}

fn void context_adapter_source_common(ContextAdapter* adapter, DString* source) {
    bool child = context_fuzz_child_frame(adapter.world);
    if (child) context_adapter_src(adapter, source, "cav expiring, field");
    String home = child ? "expiring" : "field";
    context_adapter_src(adapter, source, string::tformat("res state, %s, 8", home));
    context_adapter_src(adapter, source, "med state_m, state, field");
    context_adapter_src(adapter, source, string::tformat("res other, %s, 8", home));
    context_adapter_src(adapter, source, "med other_m, other, field");
}

fn void context_adapter_source_helpers(ContextAdapter* adapter, DString* source) {
    if (context_adapter_kind(adapter.world, ContextModelOperationKind.FRAME_ENTER)) {
        context_adapter_src(adapter, source, "proc enter:");
        context_adapter_src(adapter, source, "    res scratch, enter, 8");
        context_adapter_src(adapter, source, "    ret");
    }
    if (context_adapter_kind(adapter.world, ContextModelOperationKind.NARROW_RW)) {
        context_adapter_src(adapter, source, "proc check_rw(med output_m:rw):");
        context_adapter_src(adapter, source, "    ret");
    }
    if (context_adapter_kind(adapter.world, ContextModelOperationKind.DECAY)) {
        context_adapter_src(adapter, source, "proc expire:");
        context_adapter_src(adapter, source, "    decay expiring");
        context_adapter_src(adapter, source, "    ret");
    }
}

fn void context_adapter_source_fault(ContextAdapter* adapter, DString* source,
        int index, ContextModelOperation op) {
    context_adapter_src(adapter, source, string::tformat("proc export_%d:", index));
    context_adapter_src(adapter, source,
        string::tformat("    res scratch_%d, export_%d, 8", index, index));
    context_adapter_at(adapter, source, (int)op.line - 1,
        "    mov maximum, 9223372036854775807");
    context_adapter_at(adapter, source, (int)op.line,
        "    cadd overflow, maximum, 1");
    context_adapter_src(adapter, source, "    ret");
}

fn void context_adapter_source_task(ContextAdapter* adapter, DString* source,
        ContextModelOperation op) {
    if (op.abort) {
        context_adapter_src(adapter, source, "        mov skipped, value");
        return;
    }
    if (op.task_fault != 0) {
        context_adapter_src(adapter, source, "        mov skipped, value");
        context_adapter_at(adapter, source, (int)op.line - 1,
            "        mov maximum, 9223372036854775807");
        context_adapter_at(adapter, source, (int)op.line,
            "        cadd overflow, maximum, 1");
        return;
    }
    context_adapter_src(adapter, source, "        print value");
}

fn void context_adapter_source_enqueue(ContextAdapter* adapter, DString* source,
        int index, ContextModelOperation op) {
    context_adapter_src(adapter, source, string::tformat("proc export_%d(value):", index));
    String inputs = "state_m";
    String declaration = string::tformat("    acasc work_%d: %s -> out_%d", index, inputs, index);
    if ((op.abort || op.line != 0) && op.task_fault == 0) {
        context_adapter_at(adapter, source, (int)op.line, declaration);
    } else {
        context_adapter_src(adapter, source, declaration);
    }
    context_adapter_source_task(adapter, source, op);
    context_adapter_src(adapter, source, "    endc");
    context_adapter_src(adapter, source, "    ret");
    context_adapter_add_cascade(adapter, index, op.out);
}

fn void context_adapter_source_exports(ContextAdapter* adapter, DString* source) {
    for (int i = 0; i < adapter.world.count; i++) {
        ContextModelOperation op = adapter.world.operations[i];
        if (op.kind != ContextModelOperationKind.EXPORT || !op.enqueue) {
            if (op.kind == ContextModelOperationKind.EXPORT && op.fault_code != 0) {
                context_adapter_source_fault(adapter, source, i, op);
            } else if (op.kind == ContextModelOperationKind.EXPORT) {
                context_adapter_src(adapter, source, string::tformat("proc export_%d:", i));
                context_adapter_src(adapter, source,
                    string::tformat("    res scratch_%d, export_%d, 8", i, i));
                context_adapter_src(adapter, source, "    ret");
            }
            continue;
        }
        context_adapter_source_enqueue(adapter, source, i, op);
    }
}

fn void context_adapter_source_spare(ContextAdapter* adapter, DString* source) {
    int operation = context_adapter_task_await(adapter.world);
    if (operation < 0 || adapter.cascade_count != 1) return;
    context_adapter_src(adapter, source, "proc spare(value):");
    context_adapter_src(adapter, source, "    acasc spare_work: state_m -> spare_out");
    context_adapter_src(adapter, source, "        mov spare_value, value");
    context_adapter_src(adapter, source, "    endc");
    context_adapter_src(adapter, source, "    ret");
    context_adapter_add_cascade(adapter, operation, adapter.world.operations[operation].out);
}

fn void context_adapter_source_boot_control(ContextAdapter* adapter, DString* source,
        ContextModelOperation op) {
    context_adapter_at(adapter, source, (int)op.line - 1,
        "mov maximum, 9223372036854775807");
    context_adapter_at(adapter, source, (int)op.line, "cadd overflow, maximum, 1");
}

fn void context_adapter_source_boot(ContextAdapter* adapter, DString* source) {
    int fault_index = context_adapter_boot_fault(adapter.world);
    if (fault_index >= 0) {
        context_adapter_source_boot_control(adapter, source,
            adapter.world.operations[fault_index]);
    }
    for (int i = 0; i < adapter.world.count; i++) {
        ContextModelOperation op = adapter.world.operations[i];
        if (op.kind != ContextModelOperationKind.BOOT || !op.enqueue) continue;
        context_adapter_src(adapter, source,
            string::tformat("mov boot_arg, %d", op.value));
        context_adapter_src(adapter, source, "acasc boot_work: state_m -> boot_out");
        context_adapter_src(adapter, source, "    print boot_arg");
        context_adapter_src(adapter, source, "endc");
        context_adapter_add_cascade(adapter, i, op.out);
    }
    context_adapter_src(adapter, source, "ret");
}

fn String context_adapter_source(ContextAdapter* adapter) {
    DString source = dstring::temp();
    context_adapter_source_common(adapter, &source);
    context_adapter_source_helpers(adapter, &source);
    context_adapter_source_exports(adapter, &source);
    context_adapter_source_spare(adapter, &source);
    context_adapter_source_boot(adapter, &source);
    return source.str_view();
}


fn int context_adapter_sequence(ContextAdapter* adapter, int operation) {
    for (int i = 0; i < adapter.cascade_count; i++) {
        if (adapter.cascades[i].operation == operation) return adapter.cascades[i].sequence;
    }
    return -1;
}

fn void context_adapter_injection(ContextAdapter* adapter) {
    for (uint out = 0; out < 2; out++) {
        uint initial = adapter.world.out_generations[out];
        if (initial == 0) continue;
        for (int i = 0; i < adapter.cascade_count; i++) {
            if (adapter.cascades[i].out != out) continue;
            adapter.cascades[i].initial = initial;
            break;
        }
    }
}

fn void context_adapter_hook_counters(ContextAdapter* adapter, DString* code) {
    code.append_string("\nuint64_t rza_test_epoch(RzaContext *ctx) { return ctx->g_epoch; }\n"
        "void rza_test_set_generation(RzaContext *ctx, uint32_t value) {\n"
        "    ctx->g_runtime.next_generation = value;\n}\n"
        "void rza_test_set_epoch(RzaContext *ctx, uint64_t value) { ctx->g_epoch = value; }\n"
        "uint32_t rza_test_generation(RzaContext *ctx) {\n"
        "    return ctx->g_runtime.next_generation;\n}\n"
        "uint32_t rza_test_state(RzaContext *ctx) { return ctx->g_state; }\n"
        "uint32_t rza_test_activity(RzaContext *ctx) { return ctx->g_activity; }\n"
        "uint32_t rza_test_queue_head(RzaContext *ctx) { return ctx->g_async.head; }\n"
        "uint32_t rza_test_queue_count(RzaContext *ctx) { return ctx->g_async.count; }\n"
        "uint32_t rza_test_out(RzaContext *ctx, uint32_t sequence) {\n"
        "    (void)ctx;\n    (void)sequence;\n    switch (sequence) {\n");
    for (int i = 0; i < adapter.cascade_count; i++) {
        int seq = adapter.cascades[i].sequence;
        code.appendf("        case %d: return ctx->ac_out_gen_%d;\n", seq, seq);
    }
    code.append_string("        default: return 0;\n    }\n}\n"
        "void rza_test_set_out(RzaContext *ctx, uint32_t sequence, uint32_t value) {\n"
        "    (void)ctx;\n    (void)sequence;\n    (void)value;\n    switch (sequence) {\n");
    for (int i = 0; i < adapter.cascade_count; i++) {
        int seq = adapter.cascades[i].sequence;
        code.appendf("        case %d: ctx->ac_out_gen_%d = value; break;\n", seq, seq);
    }
    code.append_string("        default: break;\n    }\n}\n");
}

fn void context_adapter_hook_queue(ContextAdapter* adapter, DString* code) {
    if (context_adapter_task_await(adapter.world) >= 0) {
        code.append_string("static RzaResult rza_test_wrap_await(void *opaque);\n");
    }
    code.append_string("int rza_test_queue_operation(RzaContext *ctx, uint32_t position) {\n"
        "    if (position >= ctx->g_async.count) return -1;\n"
        "    uint32_t index = (ctx->g_async.head + position) % REZ_ASYNC_MAX;\n"
        "    RezAsyncRun run = ctx->g_async.tasks[index].run;\n    (void)run;\n");
    for (int i = 0; i < adapter.cascade_count; i++) {
        ContextAdapterCascade cascade = adapter.cascades[i];
        code.appendf("    if (run == ac_run_%d) return %d;\n",
            cascade.sequence, cascade.operation);
    }
    if (context_adapter_task_await(adapter.world) >= 0) {
        code.appendf("    if (run == rza_test_wrap_await) return %d;\n",
            context_adapter_task_await(adapter.world));
    }
    code.append_string("    return -1;\n}\n");
}

fn void context_adapter_hook_captures(ContextAdapter* adapter, DString* code) {
    code.append_string("int rza_test_queue_capture(RzaContext *ctx, uint32_t position,\n"
        "        int64_t *value, RezCellMed *snapshot) {\n"
        "    if (position >= ctx->g_async.count) return 1;\n"
        "    uint32_t index = (ctx->g_async.head + position) % REZ_ASYNC_MAX;\n"
        "    RezAsyncRun run = ctx->g_async.tasks[index].run;\n"
        "    (void)run;\n    (void)value;\n    (void)snapshot;\n");
    for (int i = 0; i < adapter.cascade_count; i++) {
        int sequence = adapter.cascades[i].sequence;
        code.appendf("    if (run == ac_run_%d) {\n"
            "        *value = ctx->ac_state_%d.values[0];\n"
            "        *snapshot = ctx->ac_state_%d.meds[0];\n"
            "        return 0;\n    }\n", sequence, sequence, sequence);
    }
    code.append_string("    return 1;\n}\n");
}

fn void context_adapter_hook_await(ContextAdapter* adapter, DString* code) {
    int operation = context_adapter_task_await(adapter.world);
    if (operation < 0) return;
    int sequence = context_adapter_sequence(adapter, operation);
    code.append_string("static uint32_t rza_test_nested_code;\n"
        "static uint64_t rza_test_nested_completed;\n"
        "uint32_t rza_test_await_nested_code(void) { return rza_test_nested_code; }\n"
        "uint64_t rza_test_await_nested_completed(void) {\n"
        "    return rza_test_nested_completed;\n}\n"
        "void rza_test_await_nested_clear(void) {\n"
        "    rza_test_nested_code = 0;\n    rza_test_nested_completed = 0;\n}\n");
    code.appendf("static RzaResult rza_test_wrap_await(void *opaque) {\n"
        "    RzaContext *ctx = (RzaContext *)opaque;\n"
        "    RzaAwaitResult nested = rza_await(ctx);\n"
        "    rza_test_nested_code = nested.result.code;\n"
        "    rza_test_nested_completed = nested.completed;\n"
        "    return ac_run_%d(ctx);\n}\n", sequence);
    code.appendf("int rza_test_arm_await(RzaContext *ctx) {\n"
        "    for (uint32_t i = 0; i < REZ_ASYNC_MAX; i++) {\n"
        "        if (ctx->g_async.tasks[i].run == ac_run_%d) {\n"
        "            ctx->g_async.tasks[i].run = rza_test_wrap_await;\n"
        "            return 0;\n        }\n    }\n    return 1;\n}\n", sequence);
}

char[1024 * 1024] context_adapter_read_buf;

fn void context_adapter_hook_abort(ContextAdapter* adapter, DString* code) {
    if (!context_adapter_abort(adapter.world)) return;
    for (int i = 0; i < adapter.world.count; i++) {
        if (!adapter.world.operations[i].abort) continue;
        int sequence = context_adapter_sequence(adapter, i);
        code.appendf("void rza_test_abort(RzaContext *ctx) {\n"
            "    rez_cell_med_clear(&ctx->ac_state_%d.meds[0]);\n}\n", sequence);
        return;
    }
}

fn void context_adapter_hook_capture_mutation(ContextAdapter* adapter, DString* code) {
    if (!adapter.mutate_capture || adapter.cascade_count == 0) return;
    int sequence = adapter.cascades[0].sequence;
    code.appendf("void rza_test_mutate_capture(RzaContext *ctx) {\n"
        "    ctx->ac_state_%d.meds[0].gen++;\n}\n", sequence);
}

fn void context_adapter_hook_swap(ContextAdapter* adapter, DString* code) {
    if (!adapter.swap_callbacks || adapter.cascade_count < 2) return;
    code.append_string("void rza_test_swap_callbacks(RzaContext *ctx) {\n"
        "    uint32_t first = ctx->g_async.head;\n"
        "    uint32_t second = (first + 1) % REZ_ASYNC_MAX;\n"
        "    RezAsyncRun run = ctx->g_async.tasks[first].run;\n"
        "    ctx->g_async.tasks[first].run = ctx->g_async.tasks[second].run;\n"
        "    ctx->g_async.tasks[second].run = run;\n}\n");
}

fn void? context_adapter_append_hook(ContextAdapter* adapter, String generated) {
    DString code = dstring::temp();
    context_adapter_hook_counters(adapter, &code);
    context_adapter_hook_queue(adapter, &code);
    context_adapter_hook_captures(adapter, &code);
    context_adapter_hook_await(adapter, &code);
    context_adapter_hook_abort(adapter, &code);
    context_adapter_hook_capture_mutation(adapter, &code);
    context_adapter_hook_swap(adapter, &code);
    DString library = dstring::temp();
    char[] data = read_file(generated, context_adapter_read_buf[..])!;
    library.append_string((String)data);
    library.append(code.str_view());
    write_file(generated, library.str_view())!;
}


fn void context_host_hook_declarations(ContextAdapter* adapter, DString* host) {
    host.append_string("uint64_t rza_test_epoch(RzaContext *ctx);\n"
        "void rza_test_set_epoch(RzaContext *ctx, uint64_t value);\n"
        "void rza_test_set_generation(RzaContext *ctx, uint32_t value);\n"
        "uint32_t rza_test_generation(RzaContext *ctx);\n"
        "uint32_t rza_test_state(RzaContext *ctx);\n"
        "uint32_t rza_test_activity(RzaContext *ctx);\n"
        "uint32_t rza_test_queue_head(RzaContext *ctx);\n"
        "uint32_t rza_test_queue_count(RzaContext *ctx);\n"
        "uint32_t rza_test_out(RzaContext *ctx, uint32_t sequence);\n"
        "void rza_test_set_out(RzaContext *ctx, uint32_t sequence, uint32_t value);\n"
        "int rza_test_queue_operation(RzaContext *ctx, uint32_t position);\n"
        "int rza_test_queue_capture(RzaContext *ctx, uint32_t position,\n"
        "    int64_t *value, RezCellMed *snapshot);\n");
    if (context_adapter_task_await(adapter.world) >= 0) {
        host.append_string("uint32_t rza_test_await_nested_code(void);\n"
            "uint64_t rza_test_await_nested_completed(void);\n"
            "void rza_test_await_nested_clear(void);\n"
            "int rza_test_arm_await(RzaContext *ctx);\n");
    }
    if (context_adapter_abort(adapter.world)) {
        host.append_string("void rza_test_abort(RzaContext *ctx);\n");
    }
    if (adapter.mutate_capture) {
        host.append_string("void rza_test_mutate_capture(RzaContext *ctx);\n");
    }
    if (adapter.swap_callbacks) {
        host.append_string("void rza_test_swap_callbacks(RzaContext *ctx);\n");
    }
}

fn void context_host_types(ContextAdapter* adapter, DString* host) {
    host.append_string("typedef struct {\n"
        "    RzaContext *ctx; uint32_t handler, diagnostic, diagnostic_line;\n"
        "    uint32_t diagnostic_operation, diagnostic_count;\n"
        "    uint32_t nested_code; uint64_t nested_completed;\n"
        "    bool reenter_reset, operation_unknown;\n"
        "} Observer;\n"
        "typedef struct {\n"
        "    bool metadata; int context; uint64_t epoch; uint32_t generation;\n"
        "    uint32_t root, layout; uint64_t extent; uint32_t capability, callsite;\n"
        "    RzaMediator value;\n"
        "} Slot;\n"
        "static RzaContext contexts[2];\n"
        "static Observer observers[2];\n"
        "static Slot slots[2][4];\n");
}

fn void context_host_observer(DString* host) {
    host.append_string("static bool cascade_operation(const char *operation) {\n"
        "    if (operation == NULL) return false;\n"
        "    if (strcmp(operation, \"boot_work\") == 0) return true;\n"
        "    if (strncmp(operation, \"work_\", 5) != 0) return false;\n"
        "    for (const char *p = operation + 5; *p != '\\0'; p++) {\n"
        "        if (*p < '0' || *p > '9') return false;\n    }\n"
        "    return operation[5] != '\\0';\n}\n"
        "static uint32_t operation_token(const char *operation) {\n"
        "    if (operation == NULL) return UINT32_MAX;\n"
        "    if (strcmp(operation, \"arithmetic overflow\") == 0) return 1;\n"
        "    if (strcmp(operation, \"async output generation exhausted\") == 0) return 2;\n"
        "    if (strcmp(operation, \"mediator contract\") == 0) return 3;\n"
        "    if (strcmp(operation, \"frame allocation\") == 0) return 4;\n"
        "    if (strcmp(operation, \"context reset\") == 0) return 5;\n"
        "    if (cascade_operation(operation)) return 6;\n"
        "    return UINT32_MAX;\n}\n"
        "static bool operation_map_selftest(void) {\n"
        "    return operation_token(\"arithmetic overflow\") == 1 &&\n"
        "        operation_token(\"async output generation exhausted\") == 2 &&\n"
        "        operation_token(\"mediator contract\") == 3 &&\n"
        "        operation_token(\"frame allocation\") == 4 &&\n"
        "        operation_token(\"context reset\") == 5 &&\n"
        "        operation_token(\"work_0\") == 6 && operation_token(\"work_1\") == 6 &&\n"
        "        operation_token(\"work_12\") == 6 && operation_token(\"boot_work\") == 6 &&\n"
        "        operation_token(\"work_\") == UINT32_MAX &&\n"
        "        operation_token(\"work_X\") == UINT32_MAX &&\n"
        "        operation_token(\"work_X2\") == UINT32_MAX &&\n"
        "        operation_token(\"work_1x\") == UINT32_MAX &&\n"
        "        operation_token(\"work_1_junk\") == UINT32_MAX &&\n"
        "        operation_token(\"xwork_1\") == UINT32_MAX &&\n"
        "        operation_token(\"not a production operation\") == UINT32_MAX &&\n"
        "        operation_token(NULL) == UINT32_MAX;\n}\n"
        "static void on_diagnostic(RzaDiagnostic diagnostic, void *user) {\n"
        "    Observer *observer = user;\n"
        "    observer->diagnostic = diagnostic.fault;\n"
        "    observer->diagnostic_line = diagnostic.line;\n"
        "    observer->diagnostic_operation = operation_token(diagnostic.operation);\n"
        "    if (observer->diagnostic_operation == UINT32_MAX) {\n"
        "        observer->operation_unknown = true;\n    }\n"
        "    observer->diagnostic_count++;\n"
        "    if (observer->reenter_reset) {\n"
        "        RzaResult nested = rza_context_reset(observer->ctx);\n"
        "        observer->nested_code = nested.code;\n"
        "        observer->nested_completed = 0;\n    }\n}\n"
        "[[maybe_unused]] static void operation_begin(int context, bool reenter) {\n"
        "    printf(\"O %d\\n\", context);\n"
        "    Observer *observer = &observers[context];\n"
        "    observer->nested_code = 0;\n"
        "    observer->nested_completed = 0;\n"
        "    observer->reenter_reset = reenter;\n}\n");
}

fn void context_host_slot_helpers(ContextAdapter* adapter, DString* host) {
    host.append_string("[[maybe_unused]] static Slot slot_public(\n"
        "        int context, int slot_index, uint32_t capability) {\n"
        "    RzaMediator value = slot_index == 0 ?\n"
        "        rza_med_state_m(&contexts[context]) : rza_med_other_m(&contexts[context]);\n"
        "    if (capability == RZA_MEDIATOR_RO) value = rza_med_ro(value);\n"
        "    Slot slot = { .value = value, .context = context, .root = value.export_id,\n"
        "        .layout = value.layout_id, .extent = value.snapshot.size, .callsite = 0 };\n"
        "    slot.metadata = value.context == &contexts[context] &&\n"
        "        value.export_id == (uint32_t)slot_index + 1 &&\n"
        "        value.layout_id == 0 && value.reserved == 0 && value.epoch != 0 &&\n"
        "        (value.capability == RZA_MEDIATOR_RO || value.capability == RZA_MEDIATOR_RW);\n"
        "    slot.epoch = value.epoch == 0 ? 0 : value.epoch - 1;\n"
        "    slot.capability = value.capability;\n"
        "    if (!slot.metadata) {\n"
        "        slot.context = 0; slot.root = 0; slot.layout = 0; slot.callsite = 0;\n    }\n"
        "    RezCavity *frame;\n");
    String frame = context_fuzz_child_frame(adapter.world) ? "expiring" : "field";
    host.appendf("    frame = rza_frame_%s(&contexts[context]);\n", frame);
    host.append_string("    slot.generation = value.snapshot.gen == 0 ? 0 :\n"
        "        (frame != NULL && frame->alive ? 1 : UINT32_MAX);\n"
        "    return slot;\n}\n"
        "[[maybe_unused]] static bool slot_contract(int context, Slot slot) {\n"
        "    return slot.metadata && slot.value.context == &contexts[context] &&\n"
        "        slot.value.epoch == rza_test_epoch(&contexts[context]) &&\n"
        "        slot.value.export_id == slot.root && slot.value.layout_id == slot.layout &&\n"
        "        slot.value.reserved == 0 &&\n"
        "        (slot.value.capability == RZA_MEDIATOR_RO ||\n"
        "         slot.value.capability == RZA_MEDIATOR_RW);\n}\n");
}

fn void context_host_print_helpers(DString* host) {
    host.append_string("static void descriptor_print(Slot slot) {\n"
        "    printf(\" %d %d %llu %u %u %u %llu %u %u\", slot.metadata ? 1 : 0,\n"
        "        slot.context, (unsigned long long)slot.epoch, slot.generation,\n"
        "        slot.root, slot.layout, (unsigned long long)slot.extent,\n"
        "        slot.capability, slot.callsite);\n}\n"
        "[[maybe_unused]] static void print_step(\n"
        "        int index, uint32_t code, uint32_t line,\n"
        "        uint64_t completed, int alias, bool dereferenced, uint32_t nested,\n"
        "        uint64_t nested_completed, Slot slot) {\n"
        "    printf(\"D %d %u %u %llu %d %d %u %llu\", index, code, line,\n"
        "        (unsigned long long)completed, alias, dereferenced ? 1 : 0,\n"
        "        nested, (unsigned long long)nested_completed);\n"
        "    descriptor_print(slot);\n    printf(\"\\n\");\n}\n"
        "[[maybe_unused]] static bool accumulate_out(\n"
        "        RzaContext *ctx, uint32_t sequence, uint32_t initial,\n"
        "        uint32_t *total) {\n"
        "    uint32_t actual = rza_test_out(ctx, sequence);\n"
        "    if (actual < initial) return false;\n"
        "    uint64_t sum = (uint64_t)*total + actual - initial;\n"
        "    if (sum > UINT32_MAX) return false;\n"
        "    *total = (uint32_t)sum;\n    return true;\n}\n");
}

fn void context_host_saved_declarations(ContextAdapter* adapter, DString* host) {
    for (int i = 0; i < adapter.world.count; i++) {
        if (!adapter.world.operations[i].has_saved_descriptor) continue;
        host.appendf("static Slot saved_%d;\n", i);
    }
}

fn void context_host_preamble(ContextAdapter* adapter, DString* host, String header) {
    host.append_string("#include <stdbool.h>\n#include <stdint.h>\n"
        "#include <stdio.h>\n#include <string.h>\n#include \"");
    host.append(header);
    host.append_string("\"\n");
    context_host_hook_declarations(adapter, host);
    context_host_types(adapter, host);
    context_host_saved_declarations(adapter, host);
    context_host_observer(host);
    context_host_slot_helpers(adapter, host);
    context_host_print_helpers(host);
}


fn void context_host_generation_injection(ContextAdapter* adapter, DString* host) {
    if (adapter.world.epoch != 0) {
        host.appendf("    rza_test_set_epoch(&contexts[%d], %dULL + 1);\n",
            adapter.world.injection_context, adapter.world.epoch);
    }
    if (adapter.world.next_generation == 0) return;
    host.appendf("    rza_test_set_generation(&contexts[%d], %d);\n",
        adapter.world.injection_context, adapter.world.next_generation);
}

fn void context_host_out_initializers(ContextAdapter* adapter, DString* host) {
    for (int i = 0; i < adapter.cascade_count; i++) {
        ContextAdapterCascade cascade = adapter.cascades[i];
        for (int context = 0; context < CONTEXT_MODEL_COUNT; context++) {
            uint initial = context == adapter.world.injection_context ? cascade.initial : 1;
            host.appendf("    rza_test_set_out(&contexts[%d], %d, %d);\n",
                context, cascade.sequence, initial);
        }
    }
}

fn void context_host_out_totals(ContextAdapter* adapter, DString* host, uint out) {
    uint initial = adapter.world.out_generations[out];
    if (initial == 0) initial = 1;
    host.appendf("    uint32_t out_%d = index == %d ? %d : 1;\n",
        out, adapter.world.injection_context, initial);
    for (int i = 0; i < adapter.cascade_count; i++) {
        ContextAdapterCascade cascade = adapter.cascades[i];
        if (cascade.out != out) continue;
        host.appendf("    if (!accumulate_out(ctx, %d, index == %d ? %d : 1,\n",
            cascade.sequence, adapter.world.injection_context, cascade.initial);
        host.appendf("            &out_%d)) return 1;\n", out);
    }
}

fn void context_host_print_queue(DString* host) {
    host.append_string("    uint32_t count = rza_test_queue_count(ctx);\n"
        "    uint32_t head = rza_test_queue_head(ctx);\n"
        "    for (uint32_t i = 0; i < count; i++) {\n"
        "        int operation = rza_test_queue_operation(ctx, i);\n"
        "        if (operation < 0 || operation >= 16) return 1;\n"
        "        int64_t value = 0;\n"
        "        RezCellMed capture = {0};\n"
        "        if (rza_test_queue_capture(ctx, i, &value, &capture) != 0) return 1;\n"
        "        RezCellMed current_med = rza_med_state_m(ctx).snapshot;\n"
        "        bool valid = capture.cell == current_med.cell &&\n"
        "            capture.owner == current_med.owner && capture.home == current_med.home &&\n"
        "            capture.gen == current_med.gen &&\n"
        "            capture.home_gen == current_med.home_gen &&\n"
        "            capture.size == current_med.size &&\n"
        "            capture.allocation == current_med.allocation &&\n"
        "            capture.allocation_gen == current_med.allocation_gen;\n"
        "        uint32_t slot_index = (head + i) % REZ_ASYNC_MAX;\n"
        "        printf(\"Q %d %u %d %lld %d\\n\", index, slot_index, operation,\n"
        "            (long long)value, valid ? 1 : 0);\n"
        "    }\n");
}

fn void context_host_print_context(ContextAdapter* adapter, DString* host) {
    host.append_string("static int print_context(int index) {\n"
        "    RzaContext *ctx = &contexts[index];\n"
        "    Observer *observer = &observers[index];\n"
        "    if (observer->operation_unknown) return 1;\n");
    context_host_out_totals(adapter, host, 0);
    context_host_out_totals(adapter, host, 1);
    String frame = context_fuzz_child_frame(adapter.world) ? "expiring" : "field";
    host.appendf("    RezCavity *frame = rza_frame_%s(ctx);\n", frame);
    host.append_string("    uint32_t current_generation = 0;\n"
        "    int alive = 0;\n"
        "    if (frame != NULL && frame->alive) {\n"
        "        current_generation = 1;\n        alive = 1;\n"
        "    } else if (frame != NULL && frame->generation != 0) {\n"
        "        current_generation = UINT32_MAX;\n    }\n"
        "    uint64_t epoch = rza_test_epoch(ctx);\n"
        "    printf(\"C %d %u %u %llu %u %u %u %u %d %u %u %u %u %u %u %u\\n\",\n"
        "        index, rza_test_state(ctx), rza_test_activity(ctx),\n"
        "        (unsigned long long)(epoch == 0 ? 0 : epoch - 1),\n"
        "        rza_test_generation(ctx), current_generation, out_0, out_1, alive,\n"
        "        rza_test_queue_head(ctx), rza_test_queue_count(ctx),\n"
        "        observer->diagnostic, observer->diagnostic_line,\n"
        "        observer->diagnostic_operation, observer->diagnostic_count,\n"
        "        observer->handler);\n"
        "    for (int slot = 0; slot < 4; slot++) {\n"
        "        printf(\"M %d %d\", index, slot);\n"
        "        descriptor_print(slots[index][slot]);\n"
        "        printf(\"\\n\");\n"
        "    }\n");
    context_host_print_queue(host);
    host.append_string("    return 0;\n}\n");
}

fn void context_host_save_reset(ContextAdapter* adapter, DString* host, int reset) {
    for (int i = reset + 1; i < adapter.world.count; i++) {
        ContextModelOperation op = adapter.world.operations[i];
        if (!op.has_saved_descriptor) continue;
        int nearest = -1;
        for (int j = i - 1; j >= 0; j--) {
            if (adapter.world.operations[j].kind == ContextModelOperationKind.RESET) {
                nearest = j;
                break;
            }
        }
        if (nearest == reset) {
            host.appendf("    saved_%d = slots[%d][%d];\n", i, op.source, op.slot);
        }
    }
}

fn void context_host_simple_operation(ContextAdapter* adapter, DString* host,
        int index, ContextModelOperation op) {
    host.appendf("    operation_begin(%d, %d);\n", op.context,
        op.reentry == ContextModelReentry.RESET ? 1 : 0);
    switch (op.kind) {
        case ContextModelOperationKind.BOOT:
            host.appendf("    RzaResult status_%d = rza_boot(&contexts[%d]);\n",
                index, op.context);
        case ContextModelOperationKind.EXPORT:
            if (op.enqueue) {
                host.appendf("    RzaResult status_%d = rza_export_%d(&contexts[%d], %d);\n",
                    index, index, op.context, op.value);
            } else {
                host.appendf("    RzaResult status_%d = rza_export_%d(&contexts[%d]);\n",
                    index, index, op.context);
            }
        case ContextModelOperationKind.RESET:
            context_host_save_reset(adapter, host, index);
            host.appendf("    RzaResult status_%d = rza_context_reset(&contexts[%d]);\n",
                index, op.context);
        case ContextModelOperationKind.FRAME_ENTER:
            host.appendf("    RzaResult status_%d = rza_enter(&contexts[%d]);\n",
                index, op.context);
        case ContextModelOperationKind.DECAY:
            host.appendf("    RzaResult status_%d = rza_expire(&contexts[%d]);\n",
                index, op.context);
        default:
            unreachable();
    }
    host.appendf("    print_step(%d, status_%d.code, status_%d.line, 0, 0, false,\n",
        index, index, index);
    host.appendf("        observers[%d].nested_code, observers[%d].nested_completed,\n",
        op.context, op.context);
    host.append_string("        (Slot){0});\n");
    if (op.kind == ContextModelOperationKind.RESET) {
        host.appendf("    if (status_%d.code == RZA_OK) {\n", index);
        host.appendf("        memset(slots[%d], 0, sizeof(slots[%d]));\n",
            op.context, op.context);
        host.appendf("        observers[%d].diagnostic = 0;\n", op.context);
        host.appendf("        observers[%d].diagnostic_line = 0;\n", op.context);
        host.appendf("        observers[%d].diagnostic_operation = 0;\n", op.context);
        host.appendf("        observers[%d].diagnostic_count = 0;\n    }\n", op.context);
    }
}

fn void context_host_await(ContextAdapter* adapter, DString* host,
        int index, ContextModelOperation op) {
    host.appendf("    operation_begin(%d, false);\n", op.context);
    if (context_adapter_task_await(adapter.world) >= 0) {
        host.append_string("    rza_test_await_nested_clear();\n");
        host.appendf("    if (rza_test_arm_await(&contexts[%d]) != 0) return __LINE__;\n",
            op.context);
    }
    if (context_adapter_abort(adapter.world)) {
        host.appendf("    rza_test_abort(&contexts[%d]);\n", op.context);
    }
    host.appendf("    RzaAwaitResult awaited_%d = rza_await(&contexts[%d]);\n",
        index, op.context);
    if (context_adapter_task_await(adapter.world) >= 0) {
        host.appendf("    observers[%d].nested_code = rza_test_await_nested_code();\n",
            op.context);
        host.appendf("    observers[%d].nested_completed =\n"
            "        rza_test_await_nested_completed();\n", op.context);
    }
    host.appendf("    print_step(%d, awaited_%d.result.code, awaited_%d.result.line,\n",
        index, index, index);
    host.appendf("        awaited_%d.completed, 0, false, observers[%d].nested_code,\n",
        index, op.context);
    host.appendf("        observers[%d].nested_completed, (Slot){0});\n", op.context);
}


fn void context_host_issue(DString* host, int index, ContextModelOperation op) {
    host.appendf("    Slot slot_%d = slot_public(%d, %d, %d);\n",
        index, op.context, op.slot, op.capability);
    host.appendf("    slots[%d][%d] = slot_%d;\n", op.context, op.slot, index);
    host.appendf("    print_step(%d, 0, 0, 0, 0, false, 0, 0, slot_%d);\n",
        index, index);
}

fn void context_host_narrow(DString* host, int index, ContextModelOperation op) {
    host.appendf("    Slot slot_%d = slots[%d][%d];\n", index, op.source, op.slot);
    if (op.kind == ContextModelOperationKind.NARROW_RO) {
        host.appendf("    slot_%d.value = rza_med_ro(slot_%d.value);\n", index, index);
        host.appendf("    slot_%d.capability = slot_%d.value.capability;\n", index, index);
        host.appendf("    RzaResult status_%d = {0};\n", index);
    } else {
        host.appendf("    RzaResult status_%d = rza_check_rw(&contexts[%d], slot_%d.value);\n",
            index, op.context, index);
    }
    host.appendf("    print_step(%d, status_%d.code, status_%d.line, 0, 0, false,\n",
        index, index, index);
    host.appendf("        observers[%d].nested_code, observers[%d].nested_completed, slot_%d);\n",
        op.context, op.context, index);
}

fn void context_host_deref(DString* host, int index, ContextModelOperation op) {
    if (op.has_saved_descriptor) {
        host.appendf("    Slot slot_%d = saved_%d;\n", index, index);
    } else {
        host.appendf("    Slot slot_%d = slots[%d][%d];\n", index, op.source, op.slot);
    }
    if (op.forged) {
        host.appendf("    slot_%d.metadata = false;\n", index);
        host.appendf("    slot_%d.value.export_id = 0;\n", index);
    }
    host.appendf("    void *cell_%d = rza_deref_cell(&contexts[%d], slot_%d.value);\n",
        index, op.context, index);
    host.appendf("    bool contract_%d = slot_contract(%d, slot_%d);\n",
        index, op.context, index);
    host.appendf("    uint32_t state_%d = rza_test_state(&contexts[%d]);\n",
        index, op.context);
    host.appendf("    uint32_t code_%d = state_%d == RZA_CONTEXT_EXHAUSTED ? 14 :\n",
        index, index);
    host.appendf("        (!contract_%d ? 13 : (cell_%d != NULL ? 0 : 2));\n",
        index, index);
    host.appendf("    print_step(%d, code_%d, 0, 0, 0, code_%d == 0, 0, 0, slot_%d);\n",
        index, index, index, index);
}

fn void context_host_descriptor_operation(ContextAdapter* adapter, DString* host,
        int index, ContextModelOperation op) {
    (void)adapter;
    host.appendf("    operation_begin(%d, false);\n", op.context);
    switch (op.kind) {
        case ContextModelOperationKind.ISSUE:
            context_host_issue(host, index, op);
        case ContextModelOperationKind.NARROW_RO:
        case ContextModelOperationKind.NARROW_RW:
            context_host_narrow(host, index, op);
        case ContextModelOperationKind.DEREF:
            context_host_deref(host, index, op);
        default:
            unreachable();
    }
}

fn void context_host_set_handler(DString* host, int index, ContextModelOperation op) {
    (void)index;
    host.appendf("    operation_begin(%d, false);\n", op.context);
    host.appendf("    observers[%d].handler = %d;\n", op.context, op.value);
    host.appendf("    rza_set_diagnostic_handler(&contexts[%d], on_diagnostic,\n"
        "        &observers[%d]);\n", op.context, op.context);
    host.appendf("    print_step(%d, 0, 0, 0, 0, false, 0, 0, (Slot){0});\n", index);
}

fn void context_host_operations(ContextAdapter* adapter, DString* host) {
    for (int i = 0; i < adapter.world.count; i++) {
        ContextModelOperation op = adapter.world.operations[i];
        switch (op.kind) {
            case ContextModelOperationKind.BOOT:
            case ContextModelOperationKind.EXPORT:
            case ContextModelOperationKind.RESET:
            case ContextModelOperationKind.FRAME_ENTER:
            case ContextModelOperationKind.DECAY:
                context_host_simple_operation(adapter, host, i, op);
            case ContextModelOperationKind.AWAIT:
                context_host_await(adapter, host, i, op);
            case ContextModelOperationKind.ISSUE:
            case ContextModelOperationKind.NARROW_RO:
            case ContextModelOperationKind.NARROW_RW:
            case ContextModelOperationKind.DEREF:
                context_host_descriptor_operation(adapter, host, i, op);
            case ContextModelOperationKind.SET_HANDLER:
                context_host_set_handler(host, i, op);
            default:
                unreachable();
        }
    }
}

fn String context_adapter_host(ContextAdapter* adapter, String header) {
    DString host = dstring::temp();
    context_host_preamble(adapter, &host, header);
    context_host_print_context(adapter, &host);
    host.append_string("int main(void) {\n"
        "    if (!operation_map_selftest()) return 91;\n"
        "    rza_context_init(&contexts[0]);\n"
        "    rza_context_init(&contexts[1]);\n"
        "    for (int i = 0; i < 2; i++) {\n"
        "        observers[i].ctx = &contexts[i];\n"
        "        rza_set_diagnostic_handler(&contexts[i], on_diagnostic, &observers[i]);\n"
        "    }\n");
    context_host_out_initializers(adapter, &host);
    context_host_generation_injection(adapter, &host);
    context_host_operations(adapter, &host);
    if (adapter.mutate_capture) {
        host.append_string("    rza_test_mutate_capture(&contexts[0]);\n");
    }
    if (adapter.swap_callbacks) {
        host.append_string("    rza_test_swap_callbacks(&contexts[0]);\n");
    }
    host.append_string("    if (print_context(0) != 0 || print_context(1) != 0) {\n"
        "        return 90;\n    }\n"
        "    printf(\"E\\n\");\n    return 0;\n}\n");
    return host.str_view();
}


fn long context_adapter_number(String text, bool* ok) {
    if (text.len == 0) {
        *ok = false;
        return 0;
    }
    bool negative = text[0] == '-';
    sz start = negative ? 1 : 0;
    if (start == text.len) {
        *ok = false;
        return 0;
    }
    long value = 0;
    for (sz i = start; i < text.len; i++) {
        if (text[i] < '0' || text[i] > '9') {
            *ok = false;
            return 0;
        }
        value = value * 10 + (long)(text[i] - '0');
    }
    return negative ? -value : value;
}

fn long context_adapter_field(String[] fields, sz index, bool* ok) {
    if (index >= fields.len) {
        *ok = false;
        return 0;
    }
    return context_adapter_number(fields[index], ok);
}

fn bool context_adapter_descriptor(String[] fields, sz offset,
        ContextModelDescriptor* descriptor) {
    bool ok = true;
    descriptor.metadata = context_adapter_field(fields, offset, &ok) != 0;
    descriptor.context = (int)context_adapter_field(fields, offset + 1, &ok);
    descriptor.epoch = (ulong)context_adapter_field(fields, offset + 2, &ok);
    descriptor.generation = (uint)context_adapter_field(fields, offset + 3, &ok);
    descriptor.root = (uint)context_adapter_field(fields, offset + 4, &ok);
    descriptor.layout = (uint)context_adapter_field(fields, offset + 5, &ok);
    descriptor.extent = (ulong)context_adapter_field(fields, offset + 6, &ok);
    descriptor.capability = (uint)context_adapter_field(fields, offset + 7, &ok);
    descriptor.callsite = (uint)context_adapter_field(fields, offset + 8, &ok);
    return ok;
}

fn bool context_adapter_parse_step(String line, ContextModelObservation* observed) {
    String[] fields = line.tsplit(" ", skip_empty: true);
    bool ok = true;
    int index = (int)context_adapter_field(fields, 1, &ok);
    if (!ok || fields.len != 18 || index != observed.count || index < 0 ||
            index >= CONTEXT_MODEL_STEPS_MAX) return false;
    ContextModelStep* step = &observed.steps[index];
    step.code = (uint)context_adapter_field(fields, 2, &ok);
    step.line = (uint)context_adapter_field(fields, 3, &ok);
    step.completed = (ulong)context_adapter_field(fields, 4, &ok);
    step.alias_result = (ContextModelAlias)(int)context_adapter_field(fields, 5, &ok);
    step.dereferenced = context_adapter_field(fields, 6, &ok) != 0;
    step.nested_code = (uint)context_adapter_field(fields, 7, &ok);
    step.nested_completed = (ulong)context_adapter_field(fields, 8, &ok);
    ok = context_adapter_descriptor(fields, 9, &step.descriptor) && ok;
    if (ok) observed.count++;
    return ok;
}

fn bool context_adapter_parse_context(String line, ContextModelObservation* observed,
        int* seen) {
    String[] fields = line.tsplit(" ", skip_empty: true);
    bool ok = true;
    int index = (int)context_adapter_field(fields, 1, &ok);
    if (!ok || fields.len != 17 || index < 0 || index >= CONTEXT_MODEL_COUNT) return false;
    ContextModelContext* context = &observed.contexts[index];
    context.lifecycle = (ContextModelLifecycle)(int)context_adapter_field(fields, 2, &ok);
    context.activity = (ContextModelActivity)(int)context_adapter_field(fields, 3, &ok);
    context.epoch = (ulong)context_adapter_field(fields, 4, &ok);
    context.next_generation = (uint)context_adapter_field(fields, 5, &ok);
    context.current_generation = (uint)context_adapter_field(fields, 6, &ok);
    context.out_generations[0] = (uint)context_adapter_field(fields, 7, &ok);
    context.out_generations[1] = (uint)context_adapter_field(fields, 8, &ok);
    context.frame_alive = context_adapter_field(fields, 9, &ok) != 0;
    context.queue.head = (uint)context_adapter_field(fields, 10, &ok);
    context.queue.count = (uint)context_adapter_field(fields, 11, &ok);
    context.diagnostic.fault_code = (uint)context_adapter_field(fields, 12, &ok);
    context.diagnostic.line = (uint)context_adapter_field(fields, 13, &ok);
    context.diagnostic.operation = (uint)context_adapter_field(fields, 14, &ok);
    context.diagnostic.count = (uint)context_adapter_field(fields, 15, &ok);
    context.handler = (uint)context_adapter_field(fields, 16, &ok);
    *seen |= 1 << index;
    return ok && context.queue.count <= CONTEXT_MODEL_QUEUE_MAX;
}

fn bool context_adapter_parse_descriptor_row(String line,
        ContextModelObservation* observed) {
    String[] fields = line.tsplit(" ", skip_empty: true);
    bool ok = true;
    int context = (int)context_adapter_field(fields, 1, &ok);
    int slot = (int)context_adapter_field(fields, 2, &ok);
    if (!ok || fields.len != 12 || !context_model_index_ok(context) ||
            !context_model_slot_ok(slot)) return false;
    return context_adapter_descriptor(fields, 3,
        &observed.contexts[context].descriptors[slot]);
}

fn bool context_adapter_parse_queue(String line, ContextModelObservation* observed) {
    String[] fields = line.tsplit(" ", skip_empty: true);
    bool ok = true;
    int context = (int)context_adapter_field(fields, 1, &ok);
    int slot = (int)context_adapter_field(fields, 2, &ok);
    if (!ok || fields.len != 6 || !context_model_index_ok(context) ||
            slot < 0 || slot >= CONTEXT_MODEL_QUEUE_MAX) return false;
    ContextModelTask* task = &observed.contexts[context].queue.tasks[slot];
    task.operation = (int)context_adapter_field(fields, 3, &ok);
    task.value = context_adapter_field(fields, 4, &ok);
    task.capture_valid = context_adapter_field(fields, 5, &ok) != 0;
    return ok;
}

fn ContextModelObservation context_adapter_parse(String output, int operations) {
    ContextModelObservation observed;
    String[] lines = normalize_lines(output).tsplit("\n", skip_empty: true);
    int context = -1;
    int seen = 0;
    bool ended = false;
    for (sz i = 0; i < lines.len; i++) {
        String line = lines[i];
        bool ok = true;
        if (line.starts_with("O ")) {
            context = (int)context_adapter_number(line[2..], &ok);
            ok = ok && context_model_index_ok(context);
        } else if (line.starts_with("D ")) {
            ok = context_adapter_parse_step(line, &observed);
        } else if (line.starts_with("C ")) {
            ok = context_adapter_parse_context(line, &observed, &seen);
        } else if (line.starts_with("M ")) {
            ok = context_adapter_parse_descriptor_row(line, &observed);
        } else if (line.starts_with("Q ")) {
            ok = context_adapter_parse_queue(line, &observed);
        } else if (line == "E") {
            ended = true;
        } else {
            long value = context_adapter_number(line, &ok);
            if (ok && !context_model_index_ok(context)) ok = false;
            if (ok && observed.writes[context].count >= CONTEXT_MODEL_WRITE_MAX) ok = false;
            if (ok) {
                int index = observed.writes[context].count++;
                observed.writes[context].values[index] = value;
            }
        }
        if (!ok) return { .count = -1 };
    }
    if (!ended || seen != 3 || observed.count != operations) return { .count = -1 };
    return observed;
}


fn ContextModelObservation context_adapter_tool_failure(String stage, ProcessResult result) {
    io::eprintfn("CONTEXT_FUZZ production %s failed", stage);
    print_result(result);
    return { .count = -1 };
}

fn ContextModelObservation context_adapter_io_failure(String stage) {
    io::eprintfn("CONTEXT_FUZZ production %s failed", stage);
    return { .count = -1 };
}

ulong context_adapter_serial;
bool context_adapter_capture_mutation;
bool context_adapter_swap_mutation;

fn ContextModelObservation? context_adapter_execute(ContextAdapter* adapter,
        String source_path, String generated, String host_path, String executable) {
    write_file(source_path, context_adapter_source(adapter))!;
    ProcessResult emitted = run_simple({ compiler_path(), source_path, "--emit-lib",
        "-o", generated })!;
    if (emitted.status != 0 || emitted.stdout_text.len != 0 ||
            emitted.stderr_text.len != 0) {
        return context_adapter_tool_failure("emission", emitted);
    }
    context_adapter_injection(adapter);
    context_adapter_append_hook(adapter, generated)!;
    String header = string::tformat("%s.h", generated[:generated.len - 2]);
    write_file(host_path, context_adapter_host(adapter, header))!;
    ProcessResult compiled = compile_c_sources({ generated, host_path }, executable)!;
    if (compiled.status != 0 || compiled.stderr_text.len != 0) {
        return context_adapter_tool_failure("separate compilation", compiled);
    }
    ProcessResult runtime = run_program({ executable })!;
    if (runtime.status != 0 || runtime.stderr_text.len != 0) {
        return context_adapter_tool_failure("execution", runtime);
    }
    return context_adapter_parse(runtime.stdout_text, adapter.world.count);
}

fn ContextModelObservation context_adapter_run(ContextAdapter* adapter) {
    ulong serial = context_adapter_serial++;
    String base = string::tformat("context-production-%d", serial);
    String source_path = temp_path(string::tformat("%s.rza", base));
    String generated = temp_path(string::tformat("%s.c", base));
    String host_path = temp_path(string::tformat("%s-host.c", base));
    String executable = temp_path(string::tformat("%s.exe", base));
    ContextModelObservation? observed = context_adapter_execute(adapter,
        source_path, generated, host_path, executable);
    if (catch observed) return context_adapter_io_failure("I/O");
    return observed;
}

fn ContextModelObservation context_adapter_single(ContextFuzzWorld world) {
    ContextAdapter adapter = {
        .world = world,
        .mutate_capture = context_adapter_capture_mutation,
        .swap_callbacks = context_adapter_swap_mutation,
    };
    return context_adapter_run(&adapter);
}

fn ContextModelObservation context_adapter_observe(ContextFuzzWorld world) {
    return context_adapter_single(world);
}
