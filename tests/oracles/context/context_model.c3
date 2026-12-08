module rza_tests;

const int CONTEXT_MODEL_COUNT = 2;
const int CONTEXT_MODEL_DESCRIPTORS_MAX = 4;
const int CONTEXT_MODEL_QUEUE_MAX = 64;
const int CONTEXT_MODEL_WRITE_MAX = 128;
const int CONTEXT_MODEL_STEPS_MAX = 16;

const uint CONTEXT_MODEL_OK = 0;
const uint CONTEXT_MODEL_ABORT = 1;
const uint CONTEXT_MODEL_DEAD_MEDIATOR = 2;
const uint CONTEXT_MODEL_ORDINARY_FAULT = 3;
const uint CONTEXT_MODEL_FRAME = 7;
const uint CONTEXT_MODEL_ASYNC_QUEUE = 10;
const uint CONTEXT_MODEL_ENTRY_STATE = 12;
const uint CONTEXT_MODEL_MEDIATOR_CONTRACT = 13;
const uint CONTEXT_MODEL_CONTEXT_EXHAUSTED = 14;
const uint CONTEXT_MODEL_RO = 1;
const uint CONTEXT_MODEL_RW = 2;
const uint CONTEXT_MODEL_GENERATION_MAX = 0xffffffff;
const ulong CONTEXT_MODEL_EPOCH_MAX = 0xfffffffffffffffe;

const uint CONTEXT_MODEL_DIAG_ARITHMETIC_OVERFLOW = 1;
const uint CONTEXT_MODEL_DIAG_ASYNC_OUTPUT_EXHAUSTED = 2;
const uint CONTEXT_MODEL_DIAG_MEDIATOR_CONTRACT = 3;
const uint CONTEXT_MODEL_DIAG_FRAME_ALLOCATION = 4;
const uint CONTEXT_MODEL_DIAG_CONTEXT_RESET = 5;
const uint CONTEXT_MODEL_DIAG_CASCADE_ABORT = 6;

enum ContextModelLifecycle : char {
    READY,
    BOOTED,
    BOOT_FAILED,
    EXHAUSTED,
}

enum ContextModelActivity : char {
    IDLE,
    BOOT,
    EXPORT,
    AWAIT,
    HOST,
    RESETTING,
}

enum ContextModelAlias : char {
    MAY_ALIAS,
    MUST_ALIAS,
    NO_ALIAS,
}

enum ContextModelReentry : char {
    NONE,
    RESET,
    AWAIT,
}

enum ContextModelOperationKind : char {
    BOOT,
    EXPORT,
    AWAIT,
    RESET,
    FRAME_ENTER,
    DECAY,
    ISSUE,
    NARROW_RO,
    NARROW_RW,
    DEREF,
    ALIAS,
    SET_HANDLER,
}

struct ContextModelDescriptor {
    bool metadata;
    int context;
    ulong epoch;
    uint generation;
    uint root;
    uint layout;
    ulong extent;
    uint capability;
    uint callsite;
}

struct ContextModelTask {
    int operation;
    long value;
    uint fault_code;
    uint line;
    uint out;
    bool abort;
    bool capture_valid;
    ContextModelReentry reentry;
}

struct ContextModelQueue {
    ContextModelTask[CONTEXT_MODEL_QUEUE_MAX] tasks;
    uint head;
    uint count;
}

struct ContextModelDiagnostic {
    uint fault_code;
    uint line;
    uint operation;
    uint count;
}

struct ContextModelContext {
    ContextModelLifecycle lifecycle;
    ContextModelActivity activity;
    ulong epoch;
    uint next_generation;
    uint current_generation;
    uint[2] out_generations;
    bool frame_alive;
    ContextModelDescriptor[CONTEXT_MODEL_DESCRIPTORS_MAX] descriptors;
    ContextModelQueue queue;
    ContextModelDiagnostic diagnostic;
    uint handler;
}

struct ContextModelWriteLog {
    long[CONTEXT_MODEL_WRITE_MAX] values;
    int count;
}

struct ContextModel {
    ContextModelContext[CONTEXT_MODEL_COUNT] contexts;
    ContextModelWriteLog[CONTEXT_MODEL_COUNT] writes;
    bool child_frame;
}

struct ContextModelOperation {
    int operation;
    ContextModelOperationKind kind;
    int context;
    int source;
    int slot;
    int other_slot;
    uint root;
    uint layout;
    ulong extent;
    uint capability;
    uint callsite;
    uint line;
    uint fault_code;
    uint task_fault;
    uint out;
    long value;
    bool enqueue;
    bool abort;
    bool forged;
    bool has_saved_descriptor;
    ContextModelDescriptor saved_descriptor;
    ContextModelReentry reentry;
    ContextModelReentry task_reentry;
}

struct ContextModelStep {
    uint code;
    uint line;
    ulong completed;
    ContextModelAlias alias_result;
    bool dereferenced;
    ContextModelDescriptor descriptor;
    uint nested_code;
    ulong nested_completed;
}

struct ContextModelObservation {
    int count;
    ContextModelStep[CONTEXT_MODEL_STEPS_MAX] steps;
    ContextModelContext[CONTEXT_MODEL_COUNT] contexts;
    ContextModelWriteLog[CONTEXT_MODEL_COUNT] writes;
}

fn void context_model_init(ContextModel* model) {
    *model = { .child_frame = true };
    for (int i = 0; i < CONTEXT_MODEL_COUNT; i++) {
        model.contexts[i].next_generation = 1;
        model.contexts[i].out_generations = { 1, 1 };
    }
}

fn bool context_model_index_ok(int context) {
    return context >= 0 && context < CONTEXT_MODEL_COUNT;
}

fn bool context_model_slot_ok(int slot) {
    return slot >= 0 && slot < CONTEXT_MODEL_DESCRIPTORS_MAX;
}

fn bool context_model_descriptor_state(ContextModelLifecycle lifecycle) {
    return lifecycle == ContextModelLifecycle.READY ||
        lifecycle == ContextModelLifecycle.BOOTED ||
        lifecycle == ContextModelLifecycle.BOOT_FAILED;
}

fn ContextModelDescriptor context_model_input(ContextModel* model,
        ContextModelOperation op) {
    ContextModelDescriptor descriptor = op.saved_descriptor;
    if (!op.has_saved_descriptor) {
        if (!context_model_index_ok(op.source) || !context_model_slot_ok(op.slot)) return {};
        descriptor = model.contexts[op.source].descriptors[op.slot];
    }
    if (op.forged) descriptor.metadata = false;
    return descriptor;
}

fn bool context_model_metadata_ok(ContextModel* model, int context,
        ContextModelDescriptor descriptor) {
    if (!context_model_index_ok(context)) return false;
    if (!descriptor.metadata || descriptor.context != context) return false;
    if (descriptor.epoch != model.contexts[context].epoch) return false;
    return descriptor.capability == CONTEXT_MODEL_RO ||
        descriptor.capability == CONTEXT_MODEL_RW;
}

fn void context_model_diagnostic(ContextModelContext* context, uint fault_code, uint line,
        ContextModelOperationKind operation) {
    (void)operation;
    uint token;
    switch (fault_code) {
        case CONTEXT_MODEL_ORDINARY_FAULT:
            token = CONTEXT_MODEL_DIAG_ARITHMETIC_OVERFLOW;
        case CONTEXT_MODEL_ASYNC_QUEUE:
            token = CONTEXT_MODEL_DIAG_ASYNC_OUTPUT_EXHAUSTED;
        case CONTEXT_MODEL_MEDIATOR_CONTRACT:
            token = CONTEXT_MODEL_DIAG_MEDIATOR_CONTRACT;
        case CONTEXT_MODEL_FRAME:
            token = CONTEXT_MODEL_DIAG_FRAME_ALLOCATION;
        case CONTEXT_MODEL_CONTEXT_EXHAUSTED:
            token = CONTEXT_MODEL_DIAG_CONTEXT_RESET;
        case CONTEXT_MODEL_ABORT:
            token = CONTEXT_MODEL_DIAG_CASCADE_ABORT;
        default:
            unreachable();
    }
    context.diagnostic.fault_code = fault_code;
    context.diagnostic.line = line;
    context.diagnostic.operation = token;
    context.diagnostic.count++;
}

fn void context_model_exhaust(ContextModelContext* context, uint line,
        ContextModelOperationKind operation) {
    context.lifecycle = ContextModelLifecycle.EXHAUSTED;
    context.activity = ContextModelActivity.RESETTING;
    context.current_generation = 0;
    context.frame_alive = false;
    context.descriptors = {};
    context.queue = {};
    context_model_diagnostic(context, CONTEXT_MODEL_CONTEXT_EXHAUSTED, line, operation);
}

fn uint context_model_frame_enter(ContextModelContext* context, uint line,
        ContextModelOperationKind operation) {
    if (context.next_generation == 0 ||
            context.next_generation == CONTEXT_MODEL_GENERATION_MAX) {
        context_model_diagnostic(context, CONTEXT_MODEL_FRAME, line, operation);
        return CONTEXT_MODEL_FRAME;
    }
    context.next_generation++;
    return CONTEXT_MODEL_OK;
}

fn uint context_model_enqueue_task(ContextModelContext* context,
        ContextModelOperation op) {
    if (op.out >= 2 || context.out_generations[op.out] == CONTEXT_MODEL_GENERATION_MAX) {
        context.queue = {};
        context_model_diagnostic(context, CONTEXT_MODEL_ASYNC_QUEUE, op.line, op.kind);
        return CONTEXT_MODEL_ASYNC_QUEUE;
    }
    context.out_generations[op.out]++;
    if (!context_model_enqueue(&context.queue, context_model_task(op))) {
        context.queue = {};
        context_model_diagnostic(context, CONTEXT_MODEL_ASYNC_QUEUE, op.line, op.kind);
        return CONTEXT_MODEL_ASYNC_QUEUE;
    }
    return CONTEXT_MODEL_OK;
}

fn ContextModelTask context_model_task(ContextModelOperation op) {
    return {
        .operation = op.operation,
        .value = op.value,
        .fault_code = op.task_fault,
        .line = op.line,
        .out = op.out,
        .abort = op.abort,
        .capture_valid = true,
        .reentry = op.task_reentry,
    };
}

fn bool context_model_enqueue(ContextModelQueue* queue, ContextModelTask task) {
    if (queue.count >= CONTEXT_MODEL_QUEUE_MAX || task.out >= 2) return false;
    uint index = (queue.head + queue.count) % CONTEXT_MODEL_QUEUE_MAX;
    queue.tasks[index] = task;
    queue.count++;
    return true;
}

fn ContextModelTask context_model_pop(ContextModelQueue* queue) {
    assert(queue.count > 0);
    ContextModelTask task = queue.tasks[queue.head];
    queue.tasks[queue.head] = {};
    queue.head = (queue.head + 1) % CONTEXT_MODEL_QUEUE_MAX;
    queue.count--;
    return task;
}

fn void context_model_write(ContextModel* model, int context, long value) {
    ContextModelWriteLog* writes = &model.writes[context];
    assert(writes.count < CONTEXT_MODEL_WRITE_MAX);
    writes.values[writes.count] = value;
    writes.count++;
}

fn uint context_model_reset(ContextModelContext* context) {
    if (context.activity != ContextModelActivity.IDLE) return CONTEXT_MODEL_ENTRY_STATE;
    if (context.lifecycle == ContextModelLifecycle.EXHAUSTED) {
        return CONTEXT_MODEL_CONTEXT_EXHAUSTED;
    }
    if (context.epoch == CONTEXT_MODEL_EPOCH_MAX) {
        context_model_exhaust(context, 0, ContextModelOperationKind.RESET);
        return CONTEXT_MODEL_CONTEXT_EXHAUSTED;
    }
    ulong epoch = context.epoch + 1;
    uint handler = context.handler;
    uint next_generation = context.next_generation;
    uint[2] out_generations = context.out_generations;
    *context = {
        .lifecycle = ContextModelLifecycle.READY,
        .activity = ContextModelActivity.IDLE,
        .epoch = epoch,
        .next_generation = next_generation,
        .out_generations = out_generations,
        .handler = handler,
    };
    return CONTEXT_MODEL_OK;
}

fn ContextModelStep context_model_reentry(ContextModel* model, int context,
        ContextModelReentry reentry) {
    ContextModelStep step;
    if (reentry == ContextModelReentry.NONE) return step;
    if (reentry == ContextModelReentry.RESET) {
        step.code = context_model_reset(&model.contexts[context]);
        return step;
    }
    if (model.contexts[context].activity != ContextModelActivity.IDLE) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    step.code = CONTEXT_MODEL_ENTRY_STATE;
    return step;
}

fn ContextModelStep context_model_boot(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelContext* context = &model.contexts[op.context];
    if (context.activity != ContextModelActivity.IDLE) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    if (context.lifecycle == ContextModelLifecycle.EXHAUSTED) {
        step.code = CONTEXT_MODEL_CONTEXT_EXHAUSTED;
        return step;
    }
    if (context.lifecycle != ContextModelLifecycle.READY) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    context.activity = ContextModelActivity.BOOT;
    step.code = context_model_frame_enter(context, 0, op.kind);
    if (step.code == CONTEXT_MODEL_OK && model.child_frame) {
        step.code = context_model_frame_enter(context, 1, op.kind);
        step.line = 1;
    }
    if (step.code != CONTEXT_MODEL_OK) {
        context.lifecycle = ContextModelLifecycle.BOOT_FAILED;
        context.activity = ContextModelActivity.IDLE;
        return step;
    }
    step.line = 0;
    context.current_generation = 1;
    context.frame_alive = true;
    context.lifecycle = ContextModelLifecycle.BOOTED;
    if (op.fault_code != CONTEXT_MODEL_OK) {
        context.lifecycle = ContextModelLifecycle.BOOT_FAILED;
        context.queue = {};
        step.code = op.fault_code;
        step.line = op.line;
        context_model_diagnostic(context, op.fault_code, op.line, op.kind);
        ContextModelStep nested = context_model_reentry(model, op.context, op.reentry);
        step.nested_code = nested.code;
        step.nested_completed = nested.completed;
    } else if (op.enqueue) {
        step.code = context_model_enqueue_task(context, op);
        step.line = step.code == CONTEXT_MODEL_OK ? 0 : op.line;
    }
    context.activity = ContextModelActivity.IDLE;
    return step;
}

fn ContextModelStep context_model_export(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelContext* context = &model.contexts[op.context];
    if (context.activity != ContextModelActivity.IDLE) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    if (context.lifecycle == ContextModelLifecycle.EXHAUSTED) {
        step.code = CONTEXT_MODEL_CONTEXT_EXHAUSTED;
        return step;
    }
    if (context.lifecycle != ContextModelLifecycle.BOOTED) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    context.activity = ContextModelActivity.EXPORT;
    step.code = context_model_frame_enter(context, op.line, op.kind);
    if (step.code != CONTEXT_MODEL_OK) {
        context.queue = {};
        context.activity = ContextModelActivity.IDLE;
        return step;
    }
    if (op.fault_code != CONTEXT_MODEL_OK) {
        context.queue = {};
        step.code = op.fault_code;
        step.line = op.line;
        context_model_diagnostic(context, op.fault_code, op.line, op.kind);
        ContextModelStep nested = context_model_reentry(model, op.context, op.reentry);
        step.nested_code = nested.code;
        step.nested_completed = nested.completed;
    } else if (op.enqueue) {
        step.code = context_model_enqueue_task(context, op);
        step.line = step.code == CONTEXT_MODEL_OK ? 0 : op.line;
    }
    context.activity = ContextModelActivity.IDLE;
    return step;
}

fn void context_model_nested_task_result(ContextModel* model, int context,
        ContextModelTask task, ContextModelStep* step) {
    if (task.reentry == ContextModelReentry.NONE) return;
    ContextModelStep nested = context_model_reentry(model, context, task.reentry);
    step.nested_code = nested.code;
    step.nested_completed = nested.completed;
}

fn ContextModelStep context_model_await(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelContext* context = &model.contexts[op.context];
    if (context.activity != ContextModelActivity.IDLE) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    if (context.lifecycle == ContextModelLifecycle.EXHAUSTED) {
        step.code = CONTEXT_MODEL_CONTEXT_EXHAUSTED;
        return step;
    }
    if (context.lifecycle != ContextModelLifecycle.BOOTED) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    context.activity = ContextModelActivity.AWAIT;
    while (context.queue.count > 0) {
        ContextModelTask task = context_model_pop(&context.queue);
        context_model_nested_task_result(model, op.context, task, &step);
        if (task.abort) {
            context_model_diagnostic(context, CONTEXT_MODEL_ABORT, task.line, op.kind);
            continue;
        }
        if (task.fault_code != CONTEXT_MODEL_OK) {
            step.code = task.fault_code;
            step.line = task.line;
            context_model_diagnostic(context, task.fault_code, task.line, op.kind);
            context.queue = {};
            break;
        }
        context_model_write(model, op.context, task.value);
        step.completed++;
    }
    if (context.queue.count == 0) context.queue.head = 0;
    context.activity = ContextModelActivity.IDLE;
    return step;
}

fn ContextModelStep context_model_issue(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelContext* context = &model.contexts[op.context];
    if (context.activity != ContextModelActivity.IDLE ||
            !context_model_descriptor_state(context.lifecycle)) {
        step.code = context.lifecycle == ContextModelLifecycle.EXHAUSTED ?
            CONTEXT_MODEL_CONTEXT_EXHAUSTED : CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    if (!context_model_slot_ok(op.slot)) {
        step.code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        return step;
    }
    step.descriptor = {
        .metadata = true,
        .context = op.context,
        .epoch = context.epoch,
        .generation = context.current_generation,
        .root = (uint)op.slot + 1,
        .layout = 0,
        .extent = op.extent,
        .capability = op.capability,
        .callsite = 0,
    };
    context.descriptors[op.slot] = step.descriptor;
    return step;
}

fn ContextModelStep context_model_narrow(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelContext* context = &model.contexts[op.context];
    step.descriptor = context_model_input(model, op);
    if (context.activity != ContextModelActivity.IDLE ||
            !context_model_descriptor_state(context.lifecycle)) {
        step.code = context.lifecycle == ContextModelLifecycle.EXHAUSTED ?
            CONTEXT_MODEL_CONTEXT_EXHAUSTED : CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    if (!context_model_metadata_ok(model, op.context, step.descriptor)) {
        step.code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        return step;
    }
    if (op.kind == ContextModelOperationKind.NARROW_RW &&
            step.descriptor.capability != CONTEXT_MODEL_RW) {
        step.code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        context_model_diagnostic(context, step.code, 0, op.kind);
        return step;
    }
    if (op.kind == ContextModelOperationKind.NARROW_RW) {
        step.code = context_model_frame_enter(context, op.line, op.kind);
        if (step.code != CONTEXT_MODEL_OK) return step;
    }
    if (op.kind == ContextModelOperationKind.NARROW_RO) {
        step.descriptor.capability = CONTEXT_MODEL_RO;
    }
    return step;
}

fn ContextModelStep context_model_deref(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelContext* context = &model.contexts[op.context];
    step.descriptor = context_model_input(model, op);
    if (context.activity != ContextModelActivity.IDLE ||
            !context_model_descriptor_state(context.lifecycle)) {
        step.code = context.lifecycle == ContextModelLifecycle.EXHAUSTED ?
            CONTEXT_MODEL_CONTEXT_EXHAUSTED : CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    if (!context_model_metadata_ok(model, op.context, step.descriptor)) {
        step.code = CONTEXT_MODEL_MEDIATOR_CONTRACT;
        return step;
    }
    if (!context.frame_alive || step.descriptor.generation == 0 ||
            step.descriptor.generation == CONTEXT_MODEL_GENERATION_MAX ||
            step.descriptor.generation != context.current_generation) {
        step.code = CONTEXT_MODEL_DEAD_MEDIATOR;
        return step;
    }
    step.dereferenced = true;
    return step;
}

fn ContextModelStep context_model_alias(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelDescriptor left = context_model_input(model, op);
    ContextModelOperation right_op = op;
    right_op.slot = op.other_slot;
    ContextModelDescriptor right = context_model_input(model, right_op);
    step.alias_result = ContextModelAlias.MAY_ALIAS;
    step.descriptor = left;
    if (!context_model_metadata_ok(model, op.context, left) ||
            !context_model_metadata_ok(model, op.context, right)) return step;
    if (left.callsite != op.callsite || right.callsite != op.callsite) return step;
    if (left.root != right.root) {
        step.alias_result = ContextModelAlias.NO_ALIAS;
        return step;
    }
    if (left.layout == right.layout && left.extent == right.extent) {
        step.alias_result = ContextModelAlias.MUST_ALIAS;
    }
    return step;
}

fn ContextModelStep context_model_reset_step(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    ContextModelContext* context = &model.contexts[op.context];
    step.code = context_model_reset(context);
    if (context.activity == ContextModelActivity.RESETTING) {
        ContextModelStep nested = context_model_reentry(model, op.context, op.reentry);
        step.nested_code = nested.code;
        step.nested_completed = nested.completed;
        context.activity = ContextModelActivity.IDLE;
    }
    return step;
}

fn ContextModelStep context_model_execute(ContextModel* model, ContextModelOperation op) {
    ContextModelStep step;
    if (!context_model_index_ok(op.context)) {
        step.code = CONTEXT_MODEL_ENTRY_STATE;
        return step;
    }
    ContextModelContext* context = &model.contexts[op.context];
    switch (op.kind) {
        case ContextModelOperationKind.BOOT:
            return context_model_boot(model, op);
        case ContextModelOperationKind.EXPORT:
            return context_model_export(model, op);
        case ContextModelOperationKind.AWAIT:
            return context_model_await(model, op);
        case ContextModelOperationKind.RESET:
            return context_model_reset_step(model, op);
        case ContextModelOperationKind.FRAME_ENTER:
            if (context.activity != ContextModelActivity.IDLE ||
                    context.lifecycle != ContextModelLifecycle.BOOTED) {
                step.code = context.lifecycle == ContextModelLifecycle.EXHAUSTED ?
                    CONTEXT_MODEL_CONTEXT_EXHAUSTED : CONTEXT_MODEL_ENTRY_STATE;
                return step;
            }
            context.activity = ContextModelActivity.HOST;
            step.code = context_model_frame_enter(context, op.line, op.kind);
            context.activity = ContextModelActivity.IDLE;
            return step;
        case ContextModelOperationKind.DECAY:
            if (context.activity != ContextModelActivity.IDLE) {
                step.code = CONTEXT_MODEL_ENTRY_STATE;
                return step;
            }
            if (context.lifecycle == ContextModelLifecycle.EXHAUSTED) {
                step.code = CONTEXT_MODEL_CONTEXT_EXHAUSTED;
                return step;
            }
            if (context.lifecycle != ContextModelLifecycle.BOOTED) {
                step.code = CONTEXT_MODEL_ENTRY_STATE;
                return step;
            }
            step.code = context_model_frame_enter(context, op.line, op.kind);
            if (step.code != CONTEXT_MODEL_OK) return step;
            context.frame_alive = false;
            context.current_generation = CONTEXT_MODEL_GENERATION_MAX;
            return step;
        case ContextModelOperationKind.ISSUE:
            return context_model_issue(model, op);
        case ContextModelOperationKind.NARROW_RO:
        case ContextModelOperationKind.NARROW_RW:
            return context_model_narrow(model, op);
        case ContextModelOperationKind.DEREF:
            return context_model_deref(model, op);
        case ContextModelOperationKind.ALIAS:
            return context_model_alias(model, op);
        case ContextModelOperationKind.SET_HANDLER:
            if (context.activity != ContextModelActivity.IDLE) {
                step.code = CONTEXT_MODEL_ENTRY_STATE;
                return step;
            }
            context.handler = (uint)op.value;
            return step;
        default:
            step.code = CONTEXT_MODEL_ENTRY_STATE;
            return step;
    }
}

fn ContextModelObservation context_model_apply(ContextModel* model,
        ContextModelOperation op) {
    ContextModelObservation observed = {
        .count = 1,
        .contexts = model.contexts,
        .writes = model.writes,
    };
    observed.steps[0] = context_model_execute(model, op);
    observed.contexts = model.contexts;
    observed.writes = model.writes;
    return observed;
}

fn ContextModelObservation context_model_expectation(ContextModel* model,
        ContextModelOperation[] operations) {
    assert(operations.len <= CONTEXT_MODEL_STEPS_MAX);
    ContextModelObservation observed;
    observed.count = (int)operations.len;
    for (sz i = 0; i < operations.len; i++) {
        ContextModelObservation step = context_model_apply(model, operations[i]);
        observed.steps[i] = step.steps[0];
    }
    observed.contexts = model.contexts;
    observed.writes = model.writes;
    return observed;
}
