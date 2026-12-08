#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_exhaustion.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)
#define ZERO_ASYNC_LINE 28
#define ONE_ASYNC_LINE 33
#define FAIL_LINE 21

typedef struct {
    RzaContext *ctx;
    uint32_t count;
    RzaDiagnostic diagnostic;
    uint32_t nested_reset;
    bool arm_generation;
    bool reenter_reset;
} Observer;

typedef struct {
    uint64_t epoch;
    uint32_t generation;
    uint32_t out_zero;
    uint32_t out_one;
    uint32_t state;
    uint32_t activity;
    uint32_t diagnostics;
    int64_t first;
    int64_t second;
    RezAsyncQueue queue;
    RzaMediator mediator;
} PublicState;

void rza_test_exhaustion_set_epoch(RzaContext *ctx, uint64_t value);
uint64_t rza_test_exhaustion_epoch(RzaContext *ctx);
void rza_test_exhaustion_set_generation(RzaContext *ctx, uint32_t value);
uint32_t rza_test_exhaustion_generation(RzaContext *ctx);
void rza_test_exhaustion_set_out_generation(RzaContext *ctx, uint32_t out, uint32_t value);
uint32_t rza_test_exhaustion_out_generation(RzaContext *ctx, uint32_t out);
uint32_t rza_test_exhaustion_state(RzaContext *ctx);
uint32_t rza_test_exhaustion_activity(RzaContext *ctx);
RezAsyncQueue rza_test_exhaustion_queue(RzaContext *ctx);
bool rza_test_exhaustion_queue_equal(RzaContext *ctx, const RezAsyncQueue *queue);
bool rza_test_exhaustion_pending(RzaContext *ctx, uint32_t out);

static bool same_snapshot(RezCellMed before, RezCellMed after) {
    return before.cell == after.cell && before.owner == after.owner &&
        before.home == after.home && before.gen == after.gen &&
        before.home_gen == after.home_gen && before.size == after.size &&
        before.allocation == after.allocation &&
        before.allocation_gen == after.allocation_gen;
}

static bool same_descriptor(RzaMediator before, RzaMediator after) {
    return before.context == after.context && same_snapshot(before.snapshot, after.snapshot) &&
        before.epoch == after.epoch && before.export_id == after.export_id &&
        before.layout_id == after.layout_id && before.capability == after.capability &&
        before.reserved == after.reserved;
}

static bool descriptor_zero(RzaMediator mediator) {
    RezCellMed zero = {0};
    return mediator.context == NULL && same_snapshot(mediator.snapshot, zero) &&
        mediator.epoch == 0 && mediator.export_id == 0 && mediator.layout_id == 0 &&
        mediator.capability == 0 && mediator.reserved == 0;
}

static int64_t read_at(RzaContext *ctx, RzaMediator mediator, uint64_t offset) {
    int64_t value = INT64_MIN;
    void *cell = rza_deref_cell(ctx, mediator);
    if (cell != NULL) memcpy(&value, (char *)cell + offset, sizeof(value));
    return value;
}

static void on_diagnostic(RzaDiagnostic diagnostic, void *user) {
    Observer *observer = user;
    observer->count++;
    observer->diagnostic = diagnostic;
    if (observer->arm_generation) {
        rza_test_exhaustion_set_generation(observer->ctx, UINT32_MAX);
    }
    if (observer->reenter_reset) {
        observer->nested_reset = rza_context_reset(observer->ctx).code;
    }
}

static PublicState capture_state(RzaContext *ctx, const Observer *observer) {
    PublicState state = {
        .epoch = rza_test_exhaustion_epoch(ctx),
        .generation = rza_test_exhaustion_generation(ctx),
        .out_zero = rza_test_exhaustion_out_generation(ctx, 0),
        .out_one = rza_test_exhaustion_out_generation(ctx, 1),
        .state = rza_test_exhaustion_state(ctx),
        .activity = rza_test_exhaustion_activity(ctx),
        .diagnostics = observer->count,
        .first = read_at(ctx, rza_med_state_m(ctx), 0),
        .second = read_at(ctx, rza_med_state_m(ctx), 8),
        .queue = rza_test_exhaustion_queue(ctx),
        .mediator = rza_med_state_m(ctx),
    };
    return state;
}

static int check_same_state(RzaContext *ctx, const Observer *observer, PublicState before) {
    PublicState after = capture_state(ctx, observer);
    CHECK(after.epoch == before.epoch && after.generation == before.generation);
    CHECK(after.out_zero == before.out_zero && after.out_one == before.out_one);
    CHECK(after.state == before.state && after.activity == before.activity);
    CHECK(after.diagnostics == before.diagnostics);
    CHECK(after.first == before.first && after.second == before.second);
    CHECK(rza_test_exhaustion_queue_equal(ctx, &before.queue));
    CHECK(same_descriptor(before.mediator, after.mediator));
    return 0;
}

static int check_normal_drains(RzaContext *a, RzaContext *b) {
    CHECK(rza_boot(a).code == RZA_OK && rza_boot(b).code == RZA_OK);
    CHECK(rza_enqueue_zero(a, 10).code == RZA_OK);
    CHECK(rza_enqueue_one(a, 20).code == RZA_OK);
    CHECK(rza_enqueue_zero(b, 70).code == RZA_OK);
    CHECK(rza_enqueue_one(b, 80).code == RZA_OK);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 2);
    CHECK(read_at(a, rza_med_state_m(a), 0) == 10);
    CHECK(read_at(a, rza_med_state_m(a), 8) == 20);
    CHECK(rza_test_exhaustion_queue(b).count == 2);
    CHECK(read_at(b, rza_med_state_m(b), 0) == 0);
    awaited = rza_await(b);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 2);
    CHECK(read_at(b, rza_med_state_m(b), 0) == 70);
    CHECK(read_at(b, rza_med_state_m(b), 8) == 80);
    CHECK(rza_test_exhaustion_queue(a).count == 0);
    CHECK(rza_test_exhaustion_queue(b).count == 0);
    return 0;
}

static int check_frame_exhaustion(Observer *observer) {
    static RzaContext root;
    rza_context_init(&root);
    observer->ctx = &root;
    observer->count = 0;
    rza_set_diagnostic_handler(&root, on_diagnostic, observer);
    RezCavity *root_target = rza_frame_field(&root);
    RezCavity root_before = *root_target;
    rza_test_exhaustion_set_generation(&root, UINT32_MAX);
    RzaResult status = rza_boot(&root);
    CHECK(status.code == RZA_FAULT_FRAME && status.line == 0);
    CHECK(memcmp(root_target, &root_before, sizeof(root_before)) == 0);
    CHECK(rza_test_exhaustion_generation(&root) == UINT32_MAX);
    CHECK(observer->count == 1 && observer->diagnostic.fault == RZA_FAULT_FRAME);

    static RzaContext child;
    rza_context_init(&child);
    observer->ctx = &child;
    observer->count = 0;
    rza_set_diagnostic_handler(&child, on_diagnostic, observer);
    RezCavity *child_target = rza_frame_expiring(&child);
    RezCavity child_before = *child_target;
    rza_test_exhaustion_set_generation(&child, UINT32_MAX - 1);
    status = rza_boot(&child);
    CHECK(status.code == RZA_FAULT_FRAME && status.line == 1);
    CHECK(memcmp(child_target, &child_before, sizeof(child_before)) == 0);
    CHECK(rza_frame_field(&child)->generation == UINT32_MAX - 1);
    CHECK(rza_test_exhaustion_generation(&child) == UINT32_MAX);
    CHECK(observer->count == 1 && observer->diagnostic.fault == RZA_FAULT_FRAME);
    observer->ctx = NULL;
    return 0;
}

static int check_implicit_decay(RzaContext *a, Observer *observer) {
    CHECK(rza_context_reset(a).code == RZA_OK);
    rza_test_exhaustion_set_generation(a, 3);
    CHECK(rza_boot(a).code == RZA_OK && rza_setup(a).code == RZA_OK);
    CHECK(rza_killer(a).code == RZA_OK);
    observer->count = 0;
    observer->arm_generation = true;
    RzaResult status = rza_worker(a);
    CHECK(status.code == RZA_OK);
    CHECK(rza_test_exhaustion_generation(a) == UINT32_MAX);
    CHECK(observer->count == 1 && observer->diagnostic.fault == RZA_ABORT);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 0);
    observer->count = 0;
    rza_test_exhaustion_set_generation(a, 3);
    status = rza_fail(a);
    CHECK(status.code == RZA_FAULT_ARITHMETIC_OVERFLOW && status.line == FAIL_LINE);
    CHECK(rza_test_exhaustion_generation(a) == UINT32_MAX);
    CHECK(observer->count == 1);
    CHECK(observer->diagnostic.fault == RZA_FAULT_ARITHMETIC_OVERFLOW);
    observer->arm_generation = false;
    return 0;
}

static int check_one_out_exhaustion(RzaContext *a, Observer *observer, uint32_t out) {
    CHECK(rza_context_reset(a).code == RZA_OK);
    rza_test_exhaustion_set_generation(a, 3);
    CHECK(rza_boot(a).code == RZA_OK);
    RezAsyncQueue queue = rza_test_exhaustion_queue(a);
    uint32_t generation = rza_test_exhaustion_generation(a);
    uint32_t other = rza_test_exhaustion_out_generation(a, 1 - out);
    observer->count = 0;
    rza_test_exhaustion_set_out_generation(a, out, UINT32_MAX);
    RzaResult status = out == 0 ? rza_enqueue_zero(a, 11) : rza_enqueue_one(a, 22);
    uint32_t expected_line = out == 0 ? ZERO_ASYNC_LINE : ONE_ASYNC_LINE;
    CHECK(status.code == RZA_FAULT_ASYNC_QUEUE && status.line == expected_line);
    CHECK(observer->count == 1 && observer->diagnostic.fault == RZA_FAULT_ASYNC_QUEUE);
    CHECK(observer->diagnostic.line == expected_line);
    CHECK(strcmp(observer->diagnostic.operation, "async output generation exhausted") == 0);
    CHECK(rza_test_exhaustion_out_generation(a, out) == UINT32_MAX);
    CHECK(rza_test_exhaustion_out_generation(a, 1 - out) == other);
    CHECK(rza_test_exhaustion_generation(a) == generation + 1);
    CHECK(rza_test_exhaustion_queue_equal(a, &queue));
    CHECK(!rza_test_exhaustion_pending(a, out));
    CHECK(read_at(a, rza_med_state_m(a), (uint64_t)out * 8) == 0);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 0);
    return 0;
}

static int check_terminal_epoch(RzaContext *a, Observer *observer) {
    RzaMediator stale = rza_med_state_m(a);
    CHECK(rza_context_reset(a).code == RZA_OK);
    CHECK(rza_deref_cell(a, stale) == NULL);
    CHECK(rza_boot(a).code == RZA_OK);
    RzaMediator saved = rza_med_state_m(a);
    CHECK(rza_deref_cell(a, saved) != NULL);
    uint32_t generation = rza_test_exhaustion_generation(a);
    uint32_t out_zero = rza_test_exhaustion_out_generation(a, 0);
    uint32_t out_one = rza_test_exhaustion_out_generation(a, 1);
    observer->count = 0;
    observer->reenter_reset = true;
    rza_test_exhaustion_set_epoch(a, UINT64_MAX);
    RzaResult status = rza_context_reset(a);
    CHECK(status.code == RZA_FAULT_CONTEXT_EXHAUSTED && status.line == 0);
    CHECK(observer->count == 1 && observer->nested_reset == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->diagnostic.fault == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(strcmp(observer->diagnostic.operation, "context reset") == 0);
    CHECK(rza_test_exhaustion_epoch(a) == UINT64_MAX);
    CHECK(rza_test_exhaustion_generation(a) == generation);
    CHECK(rza_test_exhaustion_out_generation(a, 0) == out_zero);
    CHECK(rza_test_exhaustion_out_generation(a, 1) == out_one);
    CHECK(rza_test_exhaustion_queue(a).count == 0);
    CHECK(descriptor_zero(rza_med_state_m(a)) && rza_deref_cell(a, saved) == NULL);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_FAULT_CONTEXT_EXHAUSTED && awaited.completed == 0);
    CHECK(rza_boot(a).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(rza_enqueue_zero(a, 1).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(rza_context_reset(a).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(observer->count == 1);
    observer->reenter_reset = false;
    return 0;
}

int main(void) {
    static RzaContext a;
    static RzaContext b;
    static Observer a_observer;
    static Observer b_observer;
    rza_context_init(&a);
    rza_context_init(&b);
    a_observer.ctx = &a;
    b_observer.ctx = &b;
    rza_set_diagnostic_handler(&a, on_diagnostic, &a_observer);
    rza_set_diagnostic_handler(&b, on_diagnostic, &b_observer);
    int status = check_normal_drains(&a, &b);
    if (status != 0) return status;
    PublicState b_state = capture_state(&b, &b_observer);
    status = check_frame_exhaustion(&a_observer);
    if (status != 0) return status;
    a_observer.ctx = &a;
    CHECK(check_same_state(&b, &b_observer, b_state) == 0);
    status = check_implicit_decay(&a, &a_observer);
    if (status != 0) return status;
    CHECK(check_same_state(&b, &b_observer, b_state) == 0);
    status = check_one_out_exhaustion(&a, &a_observer, 0);
    if (status != 0) return status;
    status = check_one_out_exhaustion(&a, &a_observer, 1);
    if (status != 0) return status;
    CHECK(check_same_state(&b, &b_observer, b_state) == 0);
    status = check_terminal_epoch(&a, &a_observer);
    if (status != 0) return status;
    CHECK(check_same_state(&b, &b_observer, b_state) == 0);
    CHECK(rza_deref_cell(&b, b_state.mediator) != NULL);
    puts("lib exhaustion ok");
    return 0;
}
