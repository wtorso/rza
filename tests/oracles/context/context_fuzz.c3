module rza_tests;

import std::io;

const int CONTEXT_FUZZ_OPERATIONS_MAX = 16;

enum ContextFuzzValid : char {
    BOOT,
    BOOT_FAULT_RETRY,
    EXPORT_FAULT_RETRY,
    EXPLICIT_AWAIT,
    FIFO,
    ENQUEUE_DURING_DRAIN,
    ASYNC_FAULT,
    ASYNC_ABORT,
    NESTED_AWAIT,
    ACTIVE_RESET,
    RESET_REUSE,
    STALE_GENERATION,
    CALLSITE_ALIAS,
    CAPABILITY_NARROWING,
    AB_ISOLATION,
    GENERATION_EXHAUSTION,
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
    uint next_generation;
    uint[2] out_generations;
}

alias ContextFuzzPredicate = fn bool(ContextFuzzWorld world);

fn ContextModelOperation context_fuzz_op(ContextModelOperationKind kind, int context) {
    return {
        .kind = kind,
        .context = context,
        .source = context,
        .layout = 3,
        .extent = 8,
        .capability = CONTEXT_MODEL_RW,
    };
}

fn ContextModelObservation context_fuzz_trace(ContextModelOperation[] operations) {
    ContextModel model;
    context_model_init(&model);
    return context_model_expectation(&model, operations);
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
        "boot fault is retryable and active reset has ENTRY_STATE precedence") && ok;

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
        model.contexts[0].epoch == 1 && model.contexts[0].handler == 7 &&
        model.contexts[0].next_generation == 1 && model.writes[0].count == 1,
        "reset starts an epoch, preserves handler and never rolls back writes") && ok;

    ok = context_model_exhaustion_answer(&model, op) && ok;
    return ok ? 0 : 1;
}

fn bool context_model_exhaustion_answer(ContextModel* model, ContextModelOperation op) {
    model.contexts[0].next_generation = CONTEXT_MODEL_GENERATION_MAX;
    op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
    ContextModelObservation observed = context_model_apply(model, op);
    bool ok = expect(observed.steps[0].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
        model.contexts[0].lifecycle == ContextModelLifecycle.EXHAUSTED &&
        model.contexts[0].current_generation == 0 &&
        model.contexts[0].next_generation == CONTEXT_MODEL_GENERATION_MAX,
        "generation exhaustion never issues a live UINT32_MAX generation");
    op = context_fuzz_op(ContextModelOperationKind.AWAIT, 0);
    observed = context_model_apply(model, op);
    ok = expect(observed.steps[0].code == CONTEXT_MODEL_CONTEXT_EXHAUSTED &&
        observed.steps[0].completed == 0 && model.contexts[0].queue.count == 0 &&
        model.contexts[0].activity == ContextModelActivity.IDLE,
        "EXHAUSTED await is terminal for the epoch and completes zero") && ok;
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
        model.contexts[0].next_generation == next,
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

fn int context_fuzz_main() {
    if (context_model_known_answers() != 0) return 1;
    if (context_fuzz_flipped_selftest() != 0) return 1;
    if (context_fuzz_shrink_selftest() != 0) return 1;
    if (context_fuzz_distinct_selftest() != 0) return 1;
    if (context_fuzz_coverage_selftest() != 0) return 1;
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
    return left.value == right.value && left.fault_code == right.fault_code &&
        left.line == right.line && left.out == right.out && left.abort == right.abort &&
        left.enqueue_during_drain == right.enqueue_during_drain &&
        left.reentry == right.reentry;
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
        case ContextFuzzValid.BOOT_FAULT_RETRY:
            op = context_fuzz_op(ContextModelOperationKind.BOOT, 0);
            op.fault_code = CONTEXT_MODEL_ORDINARY_FAULT;
            op.line = 31;
            context_fuzz_add(world, op);
            context_fuzz_add_boot(world, 0);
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
        case ContextFuzzValid.ENQUEUE_DURING_DRAIN:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_enqueue(world, 0, 5);
            world.operations[1].enqueue_during_drain = true;
            context_fuzz_add_await(world, 0);
            world.expected_completed = 2;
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
        case ContextFuzzValid.CALLSITE_ALIAS:
            context_fuzz_add_boot(world, 0);
            context_fuzz_add_issue(world, 0, 10, 7, CONTEXT_MODEL_RW);
            context_fuzz_add_issue(world, 1, 10, 7, CONTEXT_MODEL_RO);
            op = context_fuzz_op(ContextModelOperationKind.ALIAS, 0);
            op.slot = 0;
            op.other_slot = 1;
            op.callsite = 7;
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
        default:
            unreachable();
    }
}

fn ContextFuzzWorld context_fuzz_valid_world(ulong seed) {
    ContextFuzzWorld world = {
        .seed = seed,
        .valid = true,
        .scenario = (ContextFuzzValid)(seed % 16),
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
                .root = 10, .layout = 3, .extent = 8,
                .capability = CONTEXT_MODEL_RW, .callsite = 4,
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
    if (world.next_generation != 0) {
        model.contexts[context].next_generation = world.next_generation;
    }
    for (int i = 0; i < 2; i++) {
        if (world.out_generations[i] != 0) {
            model.contexts[context].out_generations[i] = world.out_generations[i];
        }
    }
}

fn ContextModelObservation context_fuzz_expectation(ContextFuzzWorld world) {
    ContextModel model;
    context_model_init(&model);
    context_fuzz_inject(world, &model);
    return context_model_expectation(&model, world.operations[:world.count]);
}

fn ContextModelObservation context_fuzz_observe(ContextFuzzWorld world) {
    ContextModel model;
    context_model_init(&model);
    context_fuzz_inject(world, &model);
    return context_model_expectation(&model, world.operations[:world.count]);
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
    io::printn("CONTEXT_FUZZ OK (128 host sequences: 64 valid + 64 invalid)");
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
            left.enqueue_during_drain != right.enqueue_during_drain ||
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
        case ContextFuzzValid.BOOT_FAULT_RETRY:
            world.operations[0].line = 100 + seed;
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
        case ContextFuzzValid.ENQUEUE_DURING_DRAIN:
            world.operations[1].value = value;
            world.operations[1].out = seed % 2;
        case ContextFuzzValid.ASYNC_FAULT:
            world.operations[1].value = value;
            world.operations[2].value = value + 1;
            world.operations[2].line = 300 + seed;
            world.operations[3].value = value + 2;
            world.operations[2].out = seed % 2;
        case ContextFuzzValid.ASYNC_ABORT:
            world.operations[1].value = value;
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
        case ContextFuzzValid.RESET_REUSE:
            world.operations[0].value = value;
            world.operations[2].value = value;
            world.operations[5].value = value + 1;
            world.operations[5].out = seed % 2;
        case ContextFuzzValid.STALE_GENERATION:
            world.operations[1].root = 10 + seed;
            world.operations[1].callsite = 4 + seed;
        case ContextFuzzValid.CALLSITE_ALIAS:
            world.operations[1].root = 10 + seed;
            world.operations[2].root = 10 + seed;
            world.operations[1].callsite = 7 + seed;
            world.operations[2].callsite = 7 + seed;
            world.operations[3].callsite = 7 + seed;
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
            world.operations[5].saved_descriptor.root = 10 + seed;
            world.operations[5].saved_descriptor.callsite = 4 + seed;
            world.operations[5].saved_descriptor.capability = capability;
        case ContextFuzzInvalid.OUT_EXHAUSTION:
            uint out = seed % 2;
            world.out_generations = { 1, 1 };
            world.out_generations[out] = CONTEXT_MODEL_GENERATION_MAX;
            world.operations[1].out = out;
            world.operations[1].value = value;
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
