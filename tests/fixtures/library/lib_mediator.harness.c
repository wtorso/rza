#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_mediator.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)
#define RESULT_CANARY INT64_C(-909)

static_assert(sizeof(RezCellMed) == 56);
static_assert(_Alignof(RezCellMed) == 8);
static_assert(sizeof(RzaMediator) == 88);
static_assert(_Alignof(RzaMediator) == 8);
static_assert(offsetof(RzaMediator, context) == 0);
static_assert(offsetof(RzaMediator, snapshot) == 8);
static_assert(offsetof(RzaMediator, epoch) == 64);
static_assert(offsetof(RzaMediator, export_id) == 72);
static_assert(offsetof(RzaMediator, layout_id) == 76);
static_assert(offsetof(RzaMediator, capability) == 80);
static_assert(offsetof(RzaMediator, reserved) == 84);
static_assert(RZA_MEDIATOR_RO == 1u && RZA_MEDIATOR_RW == 2u);
static_assert(RZA_FAULT_MEDIATOR_CONTRACT == 13);
static_assert(RZA_FAULT_CONTEXT_EXHAUSTED == 14);

typedef struct {
    RzaContext *ctx;
    uint32_t count;
    RzaDiagnostic diagnostic;
    uint32_t nested;
    bool active_zero;
} Observer;

typedef struct {
    RzaContext *ctx;
    Observer *observer;
    RezAsyncQueue queue;
    RezArena arena;
    bool pending;
    int64_t bytes;
    int64_t first;
    int64_t second;
} Boundary;

RezAsyncQueue rza_test_mediator_queue(RzaContext *ctx);
bool rza_test_mediator_queue_equal(RzaContext *ctx, const RezAsyncQueue *queue);
bool rza_test_mediator_pending(RzaContext *ctx);
RezArena rza_test_mediator_field_arena(RzaContext *ctx);
uint32_t rza_test_mediator_state(RzaContext *ctx);
uint32_t rza_test_mediator_activity(RzaContext *ctx);
void rza_test_mediator_set_generation(RzaContext *ctx, uint32_t value);
void rza_test_mediator_set_epoch(RzaContext *ctx, uint64_t value);

static RzaMediator by_value(RzaMediator mediator) {
    return mediator;
}

static bool snapshot_zero(RezCellMed snapshot) {
    return snapshot.cell == NULL && snapshot.owner == NULL && snapshot.home == NULL &&
        snapshot.gen == 0 && snapshot.home_gen == 0 && snapshot.size == 0 &&
        snapshot.allocation == NULL && snapshot.allocation_gen == 0;
}

static bool descriptor_zero(RzaMediator mediator) {
    return mediator.context == NULL && snapshot_zero(mediator.snapshot) &&
        mediator.epoch == 0 && mediator.export_id == 0 && mediator.layout_id == 0 &&
        mediator.capability == 0 && mediator.reserved == 0;
}

static bool same_snapshot(RezCellMed before, RezCellMed after) {
    return before.cell == after.cell && before.owner == after.owner &&
        before.home == after.home && before.gen == after.gen &&
        before.home_gen == after.home_gen && before.size == after.size &&
        before.allocation == after.allocation &&
        before.allocation_gen == after.allocation_gen;
}

static bool same_narrowed(RzaMediator before, RzaMediator after, uint32_t capability) {
    return before.context == after.context && same_snapshot(before.snapshot, after.snapshot) &&
        before.epoch == after.epoch && before.export_id == after.export_id &&
        before.layout_id == after.layout_id && after.capability == capability &&
        before.reserved == after.reserved;
}

static int64_t read_at(RzaContext *ctx, RzaMediator mediator, uint64_t offset) {
    int64_t value = INT64_MIN;
    void *cell = rza_deref_cell(ctx, mediator);
    if (cell != NULL) memcpy(&value, (char *)cell + offset, sizeof(value));
    return value;
}

static bool active_accessors_zero(RzaContext *ctx) {
    RzaMediator mediator = rza_med_bytes_m(ctx);
    return descriptor_zero(mediator) && rza_deref_cell(ctx, mediator) == NULL;
}

static void on_diagnostic(RzaDiagnostic diagnostic, void *user) {
    Observer *observer = user;
    observer->count++;
    observer->diagnostic = diagnostic;
    observer->active_zero = active_accessors_zero(observer->ctx);
    RzaMediator invalid = {0};
    int64_t result = RESULT_CANARY;
    observer->nested = rza_read_raw(observer->ctx, invalid, &result).code;
    if (result != RESULT_CANARY) observer->nested = UINT32_MAX;
}

static Boundary capture_boundary(RzaContext *ctx, Observer *observer) {
    Boundary boundary = { .ctx = ctx, .observer = observer };
    boundary.queue = rza_test_mediator_queue(ctx);
    boundary.arena = rza_test_mediator_field_arena(ctx);
    boundary.pending = rza_test_mediator_pending(ctx);
    boundary.bytes = read_at(ctx, rza_med_bytes_m(ctx), 0);
    boundary.first = read_at(ctx, rza_med_first_m(ctx), 0);
    boundary.second = read_at(ctx, rza_med_second_m(ctx), 0);
    observer->count = 0;
    return boundary;
}

static int check_queue_and_cells(const Boundary *boundary) {
    RzaContext *ctx = boundary->ctx;
    CHECK(rza_test_mediator_queue_equal(ctx, &boundary->queue));
    CHECK(rza_test_mediator_pending(ctx) == boundary->pending);
    RezArena arena = rza_test_mediator_field_arena(ctx);
    CHECK(arena.base == boundary->arena.base && arena.used == boundary->arena.used &&
        arena.cap == boundary->arena.cap);
    CHECK(read_at(ctx, rza_med_bytes_m(ctx), 0) == boundary->bytes);
    CHECK(read_at(ctx, rza_med_first_m(ctx), 0) == boundary->first);
    CHECK(read_at(ctx, rza_med_second_m(ctx), 0) == boundary->second);
    CHECK(rza_test_mediator_state(ctx) == RZA_CONTEXT_BOOTED);
    CHECK(rza_test_mediator_activity(ctx) == RZA_CONTEXT_IDLE);
    return 0;
}

static int expect_contract(
    Boundary *boundary,
    RzaMediator invalid,
    RzaResult status,
    int64_t result,
    const char *subject
) {
    Observer *observer = boundary->observer;
    (void)invalid;
    CHECK(status.code == RZA_FAULT_MEDIATOR_CONTRACT && status.line == 0);
    CHECK(result == RESULT_CANARY && observer->count == 1);
    CHECK(observer->diagnostic.fault == RZA_FAULT_MEDIATOR_CONTRACT);
    CHECK(observer->diagnostic.line == 0);
    CHECK(strcmp(observer->diagnostic.operation, "mediator contract") == 0);
    CHECK(strcmp(observer->diagnostic.subject, subject) == 0);
    CHECK(observer->nested == RZA_FAULT_ENTRY_STATE && observer->active_zero);
    return check_queue_and_cells(boundary);
}

static int expect_contract_null(
    Boundary *boundary,
    RzaMediator invalid,
    RzaResult status,
    int64_t result,
    const char *subject
) {
    CHECK(expect_contract(boundary, invalid, status, result, subject) == 0);
    CHECK(rza_deref_cell(boundary->ctx, invalid) == NULL);
    CHECK(boundary->observer->count == 1);
    return 0;
}

static int check_ready_accessors(RzaContext *ctx) {
    RzaContext zero = {0};
    CHECK(descriptor_zero(rza_med_bytes_m(&zero)));
    CHECK(descriptor_zero(rza_med_bytes_m(NULL)));
    RzaMediator ready = rza_med_bytes_m(ctx);
    CHECK(ready.context == ctx && ready.epoch == 1 && ready.export_id != 0);
    CHECK(ready.layout_id == 0 && ready.capability == RZA_MEDIATOR_RW);
    CHECK(ready.reserved == 0 && snapshot_zero(ready.snapshot));
    CHECK(rza_deref_cell(ctx, ready) == NULL);
    RzaMediator ro = rza_med_ro(ready);
    CHECK(same_narrowed(ready, ro, RZA_MEDIATOR_RO));
    CHECK(same_narrowed(ro, rza_med_ro(ro), RZA_MEDIATOR_RO));
    ready.capability = 0;
    CHECK(same_narrowed(ready, rza_med_ro(ready), 0));
    ready.capability = 3;
    CHECK(same_narrowed(ready, rza_med_ro(ready), 3));
    ready.capability = UINT32_MAX;
    CHECK(same_narrowed(ready, rza_med_ro(ready), UINT32_MAX));
    ready = rza_med_bytes_m(ctx);
    ready.context = (RzaContext *)(uintptr_t)1;
    CHECK(same_narrowed(ready, rza_med_ro(ready), RZA_MEDIATOR_RO));
    return 0;
}

static int check_origins(RzaContext *a, RzaContext *b) {
    RzaMediator first = rza_med_first_m(a);
    RzaMediator second = rza_med_second_m(a);
    RzaMediator other = rza_med_other_m(a);
    RzaMediator remote = rza_med_first_m(b);
    CHECK(first.export_id != 0 && second.export_id != 0);
    CHECK(first.export_id != second.export_id && first.export_id == rza_med_first_m(a).export_id);
    CHECK(first.layout_id != 0 && first.layout_id == second.layout_id);
    CHECK(other.layout_id != 0 && other.layout_id != first.layout_id);
    CHECK(rza_med_bytes_m(a).layout_id == 0);
    CHECK(first.capability == RZA_MEDIATOR_RW && first.reserved == 0);
    CHECK(first.snapshot.size == 32 && second.snapshot.size == 32);
    CHECK(other.snapshot.size == 16 && rza_med_bytes_m(a).snapshot.size == 24);
    CHECK(first.snapshot.cell != second.snapshot.cell);
    CHECK(first.context != remote.context && first.snapshot.cell != remote.snapshot.cell);
    CHECK(first.epoch == remote.epoch);
    CHECK(rza_med_produced_m(a).export_id != 0);
    CHECK(snapshot_zero(rza_med_produced_m(a).snapshot));
    return 0;
}

static int check_valid_calls(RzaContext *a, RzaContext *b) {
    RzaMediator first = by_value(rza_med_first_m(a));
    RzaMediator second = by_value(rza_med_second_m(a));
    RzaMediator bytes = by_value(rza_med_bytes_m(a));
    int64_t result = 0;
    CHECK(rza_read_ring(a, first, &result).code == RZA_OK && result == 11);
    CHECK(rza_read_ring(a, rza_med_ro(first), &result).code == RZA_OK && result == 11);
    CHECK(rza_read_raw(a, bytes, &result).code == RZA_OK && result == 73);
    RzaMediator ro_bytes = rza_med_ro(bytes);
    void *host_cell = rza_deref_cell(a, ro_bytes);
    CHECK(host_cell != NULL);
    int64_t host_value = 74;
    memcpy(host_cell, &host_value, sizeof(host_value));
    CHECK(read_at(a, ro_bytes, 0) == 74);
    host_value = 73;
    memcpy(host_cell, &host_value, sizeof(host_value));
    CHECK(rza_ordered(a, bytes, first, 7, bytes, &result).code == RZA_OK && result == 42);
    CHECK(rza_pair(a, first, 31, first, &result).code == RZA_OK && result == 31);
    CHECK(read_at(a, first, 0) == 31 && read_at(a, second, 0) == 22);
    CHECK(rza_pair(a, first, 32, second, &result).code == RZA_OK && result == 22);
    CHECK(read_at(a, first, 0) == 32 && read_at(a, second, 0) == 22);
    CHECK(rza_write_ring(a, second, 55).code == RZA_OK);
    CHECK(read_at(a, second, 0) == 55 && read_at(a, first, 0) == 32);
    CHECK(rza_write_raw(a, bytes, 99).code == RZA_OK && read_at(a, bytes, 0) == 99);
    CHECK(rza_read_ring(b, rza_med_first_m(b), &result).code == RZA_OK && result == 111);
    CHECK(read_at(a, first, 0) == 32 && read_at(b, rza_med_second_m(b), 0) == 222);
    RzaMediator original = rza_med_first_m(a);
    RzaMediator restored = rza_med_ro(original);
    CHECK(same_narrowed(original, restored, RZA_MEDIATOR_RO));
    restored.capability = RZA_MEDIATOR_RW;
    CHECK(same_narrowed(original, restored, RZA_MEDIATOR_RW));
    CHECK(memcmp(&original, &restored, sizeof(original)) == 0);
    CHECK(rza_write_ring(a, restored, 56).code == RZA_OK);
    CHECK(read_at(a, original, 0) == 56 && read_at(a, second, 0) == 55);
    CHECK(read_at(b, rza_med_first_m(b), 0) == 111);
    return 0;
}

static int check_layout_and_capability_rejection(RzaContext *a, Observer *observer) {
    RzaMediator bytes = rza_med_bytes_m(a);
    RzaMediator first = rza_med_first_m(a);
    RzaMediator other = rza_med_other_m(a);
    int64_t result = RESULT_CANARY;
    Boundary boundary = capture_boundary(a, observer);
    RzaResult status = rza_read_ring(a, bytes, &result);
    CHECK(expect_contract(&boundary, bytes, status, result, "input_m") == 0);
    boundary = capture_boundary(a, observer);
    status = rza_read_raw(a, first, &result);
    CHECK(expect_contract(&boundary, first, status, result, "input_m") == 0);
    boundary = capture_boundary(a, observer);
    status = rza_read_ring(a, other, &result);
    CHECK(expect_contract(&boundary, other, status, result, "input_m") == 0);
    boundary = capture_boundary(a, observer);
    RzaMediator ro = rza_med_ro(first);
    status = rza_write_ring(a, ro, 88);
    CHECK(expect_contract(&boundary, ro, status, RESULT_CANARY, "output_m") == 0);
    boundary = capture_boundary(a, observer);
    ro.capability = 0;
    status = rza_read_ring(a, ro, &result);
    CHECK(expect_contract_null(&boundary, ro, status, result, "input_m") == 0);
    boundary = capture_boundary(a, observer);
    ro.capability = 3;
    status = rza_read_ring(a, ro, &result);
    CHECK(expect_contract_null(&boundary, ro, status, result, "input_m") == 0);
    boundary = capture_boundary(a, observer);
    ro.capability = UINT32_MAX;
    status = rza_read_ring(a, ro, &result);
    CHECK(expect_contract_null(&boundary, ro, status, result, "input_m") == 0);
    return 0;
}

static int check_forged_rejection(RzaContext *a, Observer *observer) {
    RzaMediator forged = rza_med_bytes_m(a);
    int64_t result = RESULT_CANARY;
    Boundary boundary = capture_boundary(a, observer);
    forged.epoch++;
    RzaResult status = rza_read_raw(a, forged, &result);
    CHECK(expect_contract_null(&boundary, forged, status, result, "input_m") == 0);
    forged = rza_med_bytes_m(a);
    forged.export_id = 0;
    boundary = capture_boundary(a, observer);
    status = rza_read_raw(a, forged, &result);
    CHECK(expect_contract_null(&boundary, forged, status, result, "input_m") == 0);
    forged.export_id = UINT32_MAX;
    boundary = capture_boundary(a, observer);
    status = rza_read_raw(a, forged, &result);
    CHECK(expect_contract_null(&boundary, forged, status, result, "input_m") == 0);
    forged = rza_med_bytes_m(a);
    forged.layout_id = 1;
    boundary = capture_boundary(a, observer);
    status = rza_read_raw(a, forged, &result);
    CHECK(expect_contract_null(&boundary, forged, status, result, "input_m") == 0);
    forged = rza_med_bytes_m(a);
    forged.reserved = 1;
    boundary = capture_boundary(a, observer);
    status = rza_read_raw(a, forged, &result);
    CHECK(expect_contract_null(&boundary, forged, status, result, "input_m") == 0);
    forged = rza_med_bytes_m(a);
    forged.context = NULL;
    boundary = capture_boundary(a, observer);
    status = rza_read_raw(a, forged, &result);
    CHECK(expect_contract_null(&boundary, forged, status, result, "input_m") == 0);
    return 0;
}

static int check_source_order_and_cross(
    RzaContext *a,
    RzaContext *b,
    Observer *a_observer,
    Observer *b_observer
) {
    RzaMediator first = rza_med_first_m(a);
    RzaMediator other = rza_med_other_m(a);
    RzaMediator bytes = rza_med_bytes_m(a);
    int64_t result = RESULT_CANARY;
    Boundary boundary = capture_boundary(a, a_observer);
    RzaResult status = rza_ordered(a, first, other, 1, bytes, &result);
    CHECK(expect_contract(&boundary, first, status, result, "ordered_first_m") == 0);
    boundary = capture_boundary(a, a_observer);
    status = rza_ordered(a, bytes, other, 1, bytes, &result);
    CHECK(expect_contract(&boundary, other, status, result, "ordered_second_m") == 0);
    RzaMediator remote = rza_med_first_m(b);
    boundary = capture_boundary(a, a_observer);
    Boundary remote_boundary = capture_boundary(b, b_observer);
    status = rza_read_ring(a, remote, &result);
    CHECK(expect_contract_null(&boundary, remote, status, result, "input_m") == 0);
    CHECK(b_observer->count == 0);
    remote_boundary.observer->count = 0;
    CHECK(check_queue_and_cells(&remote_boundary) == 0);
    return 0;
}

static int check_body_faults(RzaContext *a, Observer *observer) {
    int64_t result = RESULT_CANARY;
    observer->count = 0;
    RzaResult status = rza_read_raw(a, rza_med_short_m(a), &result);
    CHECK(status.code == RZA_FAULT_OUT_OF_BOUNDS && result == RESULT_CANARY);
    CHECK(observer->count == 1 && observer->diagnostic.fault == status.code);
    CHECK(strcmp(observer->diagnostic.operation, "out of bounds") == 0);
    CHECK(strcmp(observer->diagnostic.subject, "input_m") == 0);
    observer->count = 0;
    status = rza_read_view(a, rza_med_short_m(a), &result);
    CHECK(status.code == RZA_FAULT_VIEW && result == RESULT_CANARY);
    CHECK(observer->count == 1 && observer->diagnostic.fault == status.code);
    CHECK(strcmp(observer->diagnostic.operation, "invalid view") == 0);
    CHECK(strcmp(observer->diagnostic.subject, "read_window_m") == 0);
    observer->count = 0;
    status = rza_read_raw(a, rza_med_dead_m(a), &result);
    CHECK(status.code == RZA_FAULT_DEAD_MEDIATOR && result == RESULT_CANARY);
    CHECK(observer->count == 1 && observer->diagnostic.fault == status.code);
    CHECK(strcmp(observer->diagnostic.operation, "dead mediator") == 0);
    CHECK(strcmp(observer->diagnostic.subject, "input_m") == 0);
    return 0;
}

static int check_dead_and_stale(RzaContext *a, Observer *observer) {
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    RzaMediator stale = rza_med_produced_m(a);
    CHECK(!snapshot_zero(stale.snapshot) && rza_deref_cell(a, stale) != NULL);
    CHECK(rza_produce(a, rza_med_bytes_m(a)).code == RZA_OK);
    CHECK(snapshot_zero(rza_med_produced_m(a).snapshot));
    CHECK(rza_deref_cell(a, stale) == NULL);
    Boundary boundary = capture_boundary(a, observer);
    int64_t result = 0;
    RzaResult status = rza_unused(a, stale, &result);
    CHECK(status.code == RZA_OK && result == 42 && observer->count == 0);
    CHECK(check_queue_and_cells(&boundary) == 0);
    result = 0;
    status = rza_capture(a, stale, &result);
    CHECK(status.code == RZA_OK && result == 42 && observer->count == 1);
    CHECK(observer->diagnostic.fault == RZA_ABORT && observer->diagnostic.line != 0);
    CHECK(strcmp(observer->diagnostic.operation, "capture") == 0);
    CHECK(strcmp(observer->diagnostic.subject, "input_m") == 0);
    CHECK(check_queue_and_cells(&boundary) == 0);
    awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    CHECK(rza_deref_cell(a, rza_med_produced_m(a)) != NULL);
    observer->count = 0;
    result = 0;
    CHECK(rza_unused(a, rza_med_dead_m(a), &result).code == RZA_OK && result == 42);
    CHECK(observer->count == 0);
    boundary = capture_boundary(a, observer);
    RzaMediator dead = rza_med_dead_m(a);
    result = RESULT_CANARY;
    status = rza_capture(a, dead, &result);
    CHECK(expect_contract_null(&boundary, dead, status, result, "input_m") == 0);
    return 0;
}

static int check_forward_and_views(RzaContext *a, Observer *observer) {
    observer->count = 0;
    RzaMediator ro = rza_med_ro(rza_med_bytes_m(a));
    CHECK(rza_forward(a, ro).code == RZA_OK && observer->count == 0);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    CHECK(rza_capture_view(a, ro).code == RZA_OK && observer->count == 0);
    awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    int64_t result = 0;
    CHECK(rza_read_view(a, ro, &result).code == RZA_OK && result == 99);
    return 0;
}

static int check_stale_epoch(RzaContext *a, Observer *observer) {
    RzaMediator stale = rza_med_first_m(a);
    CHECK(rza_context_reset(a).code == RZA_OK);
    CHECK(rza_boot(a).code == RZA_OK);
    CHECK(rza_med_first_m(a).epoch != stale.epoch);
    Boundary boundary = capture_boundary(a, observer);
    int64_t result = RESULT_CANARY;
    RzaResult status = rza_read_ring(a, stale, &result);
    CHECK(expect_contract_null(&boundary, stale, status, result, "input_m") == 0);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    return 0;
}

static int check_terminal_states(void) {
    static RzaContext ctx;
    static Observer observer;
    rza_context_init(&ctx);
    observer.ctx = &ctx;
    rza_set_diagnostic_handler(&ctx, on_diagnostic, &observer);
    rza_test_mediator_set_generation(&ctx, UINT32_MAX);
    CHECK(rza_boot(&ctx).code == RZA_FAULT_FRAME);
    CHECK(rza_test_mediator_state(&ctx) == RZA_CONTEXT_BOOT_FAILED);
    uint32_t diagnostics = observer.count;
    RzaMediator saved = rza_med_bytes_m(&ctx);
    CHECK(saved.context == &ctx && saved.export_id != 0 && snapshot_zero(saved.snapshot));
    CHECK(rza_deref_cell(&ctx, saved) == NULL);
    saved.capability = 0;
    int64_t result = RESULT_CANARY;
    CHECK(rza_read_raw(&ctx, saved, &result).code == RZA_FAULT_ENTRY_STATE);
    CHECK(result == RESULT_CANARY && observer.count == diagnostics);
    rza_test_mediator_set_epoch(&ctx, UINT64_MAX);
    CHECK(rza_context_reset(&ctx).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(descriptor_zero(rza_med_bytes_m(&ctx)));
    CHECK(rza_deref_cell(&ctx, saved) == NULL);
    CHECK(rza_read_raw(&ctx, saved, &result).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(result == RESULT_CANARY);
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
    int status = check_ready_accessors(&a);
    if (status != 0) return status;
    CHECK(rza_boot(&a).code == RZA_OK && rza_boot(&b).code == RZA_OK);
    CHECK(rza_seed(&a, 11).code == RZA_OK);
    CHECK(rza_write_ring(&a, rza_med_second_m(&a), 22).code == RZA_OK);
    CHECK(rza_write_raw(&a, rza_med_bytes_m(&a), 73).code == RZA_OK);
    CHECK(rza_seed(&b, 111).code == RZA_OK);
    CHECK(rza_write_ring(&b, rza_med_second_m(&b), 222).code == RZA_OK);
    CHECK(rza_write_raw(&b, rza_med_bytes_m(&b), 173).code == RZA_OK);
    status = check_origins(&a, &b);
    if (status != 0) return status;
    status = check_layout_and_capability_rejection(&a, &a_observer);
    if (status != 0) return status;
    status = check_forged_rejection(&a, &a_observer);
    if (status != 0) return status;
    status = check_source_order_and_cross(&a, &b, &a_observer, &b_observer);
    if (status != 0) return status;
    status = check_valid_calls(&a, &b);
    if (status != 0) return status;
    status = check_dead_and_stale(&a, &a_observer);
    if (status != 0) return status;
    status = check_forward_and_views(&a, &a_observer);
    if (status != 0) return status;
    status = check_body_faults(&a, &a_observer);
    if (status != 0) return status;
    status = check_stale_epoch(&a, &a_observer);
    if (status != 0) return status;
    status = check_terminal_states();
    if (status != 0) return status;
    CHECK(rza_context_reset(&b).code == RZA_OK);
    puts("lib mediator ok");
    return 0;
}
