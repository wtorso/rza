#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_context.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)
#define GUARD_SIZE 32

typedef struct {
    unsigned char before[GUARD_SIZE];
    RzaContext context;
    unsigned char after[GUARD_SIZE];
} ContextBox;

typedef struct {
    RzaContext *context;
    RzaMediator saved;
    RzaDiagnostic diagnostic;
    uint32_t primary_count;
    uint32_t alternate_count;
    uint32_t nested_boot;
    uint32_t nested_export;
    uint32_t nested_await;
    uint32_t nested_reset;
    uint64_t nested_completed;
    bool nested_result_unchanged;
    bool active_accessors_null;
    bool switch_handler;
} Observer;

static unsigned char expected_guard[GUARD_SIZE];

void rza_test_context_set_epoch(RzaContext *ctx, uint64_t value);
uint64_t rza_test_context_epoch(RzaContext *ctx);
void rza_test_context_set_generation(RzaContext *ctx, uint32_t value);
uint32_t rza_test_context_generation(RzaContext *ctx);
void rza_test_context_set_crc(RzaContext *ctx, int32_t value);
int32_t rza_test_context_crc(RzaContext *ctx);
uint32_t rza_test_context_out_generation(RzaContext *ctx);
int rza_test_context_queue_success(RzaContext *ctx);
int rza_test_context_queue_fault(RzaContext *ctx);
bool rza_test_context_queue_clear(RzaContext *ctx);

static bool mediator_is_zero(RzaMediator mediator) {
    RezCellMed snapshot = mediator.snapshot;
    return snapshot.cell == NULL && snapshot.owner == NULL && snapshot.home == NULL &&
        snapshot.gen == 0 && snapshot.home_gen == 0 && snapshot.size == 0 &&
        snapshot.allocation == NULL && snapshot.allocation_gen == 0;
}

static bool guards_ok(ContextBox *box) {
    return memcmp(box->before, expected_guard, GUARD_SIZE) == 0 &&
        memcmp(box->after, expected_guard, GUARD_SIZE) == 0;
}

static int64_t read_word(RzaContext *ctx, uint64_t offset) {
    int64_t value = INT64_MIN;
    void *cell = rza_deref_cell(ctx, rza_med_state_m(ctx));
    if (cell != NULL) memcpy(&value, (char *)cell + offset, sizeof(value));
    return value;
}

static int record_reentry(Observer *observer) {
    int64_t result = -707;
    uint32_t before = observer->primary_count + observer->alternate_count;
    observer->nested_boot = rza_boot(observer->context).code;
    observer->nested_export = rza_write(observer->context, 1, 2, &result).code;
    RzaAwaitResult awaited = rza_await(observer->context);
    observer->nested_await = awaited.result.code;
    observer->nested_completed = awaited.completed;
    observer->nested_reset = rza_context_reset(observer->context).code;
    observer->nested_result_unchanged = result == -707;
    observer->active_accessors_null =
        rza_frame_field(observer->context) == NULL &&
        mediator_is_zero(rza_med_state_m(observer->context)) &&
        rza_deref_cell(observer->context, observer->saved) == NULL &&
        rza_arena_alloc(observer->context, (RezCavity *)(uintptr_t)1, 8) == NULL;
    CHECK(observer->primary_count + observer->alternate_count == before);
    return 0;
}

static void on_alternate(RzaDiagnostic diagnostic, void *user);

static void on_primary(RzaDiagnostic diagnostic, void *user) {
    Observer *observer = user;
    observer->primary_count++;
    observer->diagnostic = diagnostic;
    if (record_reentry(observer) != 0) observer->nested_export = UINT32_MAX;
    if (observer->switch_handler) {
        rza_set_diagnostic_handler(observer->context, on_alternate, observer);
    }
}

static void on_alternate(RzaDiagnostic diagnostic, void *user) {
    Observer *observer = user;
    observer->alternate_count++;
    observer->diagnostic = diagnostic;
}

static void use_primary(Observer *observer) {
    rza_set_diagnostic_handler(observer->context, on_primary, observer);
}

static void use_alternate(Observer *observer) {
    rza_set_diagnostic_handler(observer->context, on_alternate, observer);
}

static void initialize_box(ContextBox *box, Observer *observer) {
    memset(box, 0, sizeof(*box));
    memset(box->before, 0xa5, GUARD_SIZE);
    memset(box->after, 0xa5, GUARD_SIZE);
    memset(observer, 0, sizeof(*observer));
    observer->context = &box->context;
    rza_context_init(&box->context);
}

static int check_ready_and_boot(ContextBox *box, Observer *observer) {
    RzaContext *ctx = &box->context;
    CHECK(guards_ok(box) && rza_rez3ext_abi() == 6 && REZ3EXT_ABI == 6);
    CHECK(rza_test_context_epoch(ctx) == 1);
    CHECK(rza_test_context_generation(ctx) == 1);
    CHECK(rza_test_context_out_generation(ctx) == 1);
    CHECK(rza_test_context_crc(ctx) == -1);
    CHECK(rza_frame_field(ctx) != NULL && !rza_frame_field(ctx)->alive);
    CHECK(rza_frame_write(ctx) != NULL && !rza_frame_write(ctx)->alive);
    CHECK(mediator_is_zero(rza_med_state_m(ctx)));
    CHECK(mediator_is_zero(rza_med_latent_m(ctx)));
    CHECK(rza_write(ctx, 1, 2, (int64_t *)(uintptr_t)1).code == RZA_FAULT_ENTRY_STATE);
    RzaAwaitResult awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_FAULT_ENTRY_STATE && awaited.completed == 0);
    CHECK(rza_arena_alloc(ctx, (RezCavity *)(uintptr_t)1, 8) == NULL);
    RzaMediator forged = {
        .snapshot = { .cell = &awaited, .owner = (RezCavity *)(uintptr_t)1 }
    };
    CHECK(rza_deref_cell(ctx, forged) == NULL);
    CHECK(rza_context_reset(ctx).code == RZA_OK);
    CHECK(rza_test_context_epoch(ctx) == 2 && guards_ok(box));
    CHECK(mediator_is_zero(rza_med_state_m(ctx)) && read_word(ctx, 0) == INT64_MIN);
    CHECK(rza_boot(ctx).code == RZA_OK && rza_test_context_epoch(ctx) == 2);
    CHECK(rza_test_context_out_generation(ctx) == 2);
    awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    CHECK(read_word(ctx, 0) == 1 && !mediator_is_zero(rza_med_state_m(ctx)));
    CHECK(!mediator_is_zero(rza_med_boot_out_m(ctx)));
    CHECK(mediator_is_zero(rza_med_latent_m(ctx)));
    observer->saved = rza_med_state_m(ctx);
    CHECK(rza_boot(ctx).code == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->primary_count == 0 && observer->alternate_count == 0);
    awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 0);
    void *allocated = rza_arena_alloc(ctx, rza_frame_field(ctx), 8);
    CHECK(allocated != NULL && *(uint64_t *)allocated == 0);
    CHECK(rza_arena_alloc(ctx, rza_frame_write(ctx), 8) == NULL);
    CHECK(observer->primary_count == 0 && observer->alternate_count == 0);
    int64_t result = -1;
    CHECK(rza_write(ctx, 7, 9, &result).code == RZA_OK && result == 16);
    CHECK(read_word(ctx, 0) == 7 && read_word(ctx, 8) == 9);
    CHECK(rza_write(ctx, 3, 4, NULL).code == RZA_OK && read_word(ctx, 0) == 3);
    return 0;
}

static int check_export_fault(ContextBox *box, Observer *observer) {
    RzaContext *ctx = &box->context;
    observer->switch_handler = true;
    use_primary(observer);
    int64_t result = -808;
    RzaResult fault = rza_fail(ctx, 55, &result);
    CHECK(fault.code == RZA_FAULT_ARITHMETIC_OVERFLOW && fault.line == 18);
    CHECK(result == -808 && read_word(ctx, 0) == 55);
    CHECK(observer->primary_count == 1 && observer->alternate_count == 0);
    CHECK(observer->diagnostic.fault == fault.code && observer->diagnostic.line == 18);
    CHECK(strcmp(observer->diagnostic.operation, "arithmetic overflow") == 0);
    CHECK(observer->nested_boot == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_export == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_await == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_reset == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_completed == 0 && observer->nested_result_unchanged);
    CHECK(observer->active_accessors_null);
    fault = rza_fail(ctx, 66, &result);
    CHECK(fault.code == RZA_FAULT_ARITHMETIC_OVERFLOW && read_word(ctx, 0) == 66);
    CHECK(observer->primary_count == 1 && observer->alternate_count == 1);
    result = -1;
    CHECK(rza_write(ctx, 20, 22, &result).code == RZA_OK && result == 42);
    observer->switch_handler = false;
    use_primary(observer);
    return 0;
}

static int check_reset_and_isolation(ContextBox *first, Observer *first_observer,
        ContextBox *second, Observer *second_observer) {
    RzaContext *a = &first->context;
    RzaContext *b = &second->context;
    initialize_box(second, second_observer);
    use_primary(second_observer);
    CHECK(rza_boot(b).code == RZA_OK);
    RzaAwaitResult awaited = rza_await(b);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    int64_t result = 0;
    CHECK(rza_write(b, 100, 200, &result).code == RZA_OK && result == 300);
    CHECK(read_word(a, 0) == 20 && read_word(b, 0) == 100);
    CHECK(rza_deref_cell(a, rza_med_state_m(b)) == NULL);
    CHECK(rza_deref_cell(b, first_observer->saved) == NULL);
    CHECK(rza_arena_alloc(a, rza_frame_field(b), 8) == NULL);
    CHECK(rza_arena_alloc(a, (RezCavity *)((char *)rza_frame_field(a) + 1), 8) == NULL);
    CHECK(rza_arena_alloc(a, (RezCavity *)(uintptr_t)1, 8) == NULL);
    CHECK(rza_test_context_queue_success(a) == 0);
    CHECK(!rza_test_context_queue_clear(a));
    uint32_t generation = rza_test_context_generation(a);
    uint32_t out_generation = rza_test_context_out_generation(a);
    rza_test_context_set_crc(a, 1);
    RzaMediator stale = rza_med_state_m(a);
    CHECK(rza_context_reset(a).code == RZA_OK);
    CHECK(rza_test_context_epoch(a) == 3 && rza_test_context_epoch(b) == 1);
    CHECK(rza_test_context_generation(a) == generation);
    CHECK(rza_test_context_out_generation(a) == out_generation);
    CHECK(rza_test_context_crc(a) == 1 && rza_test_context_queue_clear(a));
    CHECK(rza_deref_cell(a, stale) == NULL && read_word(b, 0) == 100);
    CHECK(mediator_is_zero(rza_med_state_m(a)));
    CHECK(rza_boot(a).code == RZA_OK);
    awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    CHECK(read_word(a, 0) == 1);
    CHECK(read_word(b, 0) == 100 && second_observer->primary_count == 0);
    CHECK(rza_test_context_out_generation(a) == out_generation + 1);
    CHECK(rza_deref_cell(a, stale) == NULL && guards_ok(first) && guards_ok(second));
    uint32_t primary_before = first_observer->primary_count;
    CHECK(rza_fail(a, 77, NULL).code == RZA_FAULT_ARITHMETIC_OVERFLOW);
    CHECK(first_observer->primary_count == primary_before + 1);
    CHECK(second_observer->primary_count == 0);
    CHECK(rza_fail(b, 88, NULL).code == RZA_FAULT_ARITHMETIC_OVERFLOW);
    CHECK(second_observer->primary_count == 1);
    CHECK(first_observer->primary_count == primary_before + 1);
    first_observer->saved = rza_med_state_m(a);
    return 0;
}

static int check_failed_boot(ContextBox *box, Observer *observer) {
    RzaContext *ctx = &box->context;
    initialize_box(box, observer);
    use_primary(observer);
    rza_test_context_set_generation(ctx, UINT32_MAX);
    RzaResult fault = rza_boot(ctx);
    CHECK(fault.code == RZA_FAULT_FRAME && fault.line == 0);
    CHECK(observer->primary_count == 1);
    CHECK(strcmp(observer->diagnostic.operation, "frame allocation") == 0);
    CHECK(strcmp(observer->diagnostic.subject, "field") == 0);
    CHECK(observer->nested_boot == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_reset == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->active_accessors_null);
    CHECK(rza_boot(ctx).code == RZA_FAULT_FRAME);
    CHECK(observer->primary_count == 2);
    CHECK(rza_write(ctx, 1, 2, NULL).code == RZA_FAULT_ENTRY_STATE);
    RzaAwaitResult awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_FAULT_ENTRY_STATE && awaited.completed == 0);
    CHECK(observer->primary_count == 2 && observer->alternate_count == 0);
    CHECK(rza_frame_field(ctx) != NULL && mediator_is_zero(rza_med_state_m(ctx)));
    uint32_t generation = rza_test_context_generation(ctx);
    CHECK(rza_context_reset(ctx).code == RZA_OK);
    CHECK(rza_test_context_generation(ctx) == generation);
    CHECK(rza_test_context_epoch(ctx) == 2 && observer->primary_count == 2);
    rza_test_context_set_generation(ctx, 1);
    CHECK(rza_boot(ctx).code == RZA_OK);
    awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    CHECK(read_word(ctx, 0) == 1);
    observer->saved = rza_med_state_m(ctx);
    return 0;
}

static int check_drain_reentry(ContextBox *box, Observer *observer) {
    RzaContext *ctx = &box->context;
    observer->primary_count = 0;
    observer->alternate_count = 0;
    use_primary(observer);
    CHECK(rza_test_context_queue_fault(ctx) == 0);
    RzaAwaitResult awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_FAULT_DIVISION && awaited.result.line == 23);
    CHECK(awaited.completed == 0 && observer->primary_count == 1);
    CHECK(strcmp(observer->diagnostic.operation, "division") == 0);
    CHECK(observer->nested_boot == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_export == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_await == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_reset == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->active_accessors_null && rza_test_context_queue_clear(ctx));
    awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 0);
    return 0;
}

static int check_exhaustion(ContextBox *box, Observer *observer,
        ContextBox *other) {
    RzaContext *ctx = &box->context;
    observer->primary_count = 0;
    observer->alternate_count = 0;
    use_primary(observer);
    observer->saved = rza_med_state_m(ctx);
    RezCavity *frame = rza_frame_field(ctx);
    uint32_t generation = rza_test_context_generation(ctx);
    uint32_t out_generation = rza_test_context_out_generation(ctx);
    rza_test_context_set_crc(ctx, 1);
    rza_test_context_set_epoch(ctx, UINT64_MAX);
    CHECK(rza_context_reset(ctx).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(observer->primary_count == 1 && observer->alternate_count == 0);
    CHECK(observer->diagnostic.fault == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(observer->diagnostic.line == 0 && observer->diagnostic.subject == NULL);
    CHECK(strcmp(observer->diagnostic.operation, "context reset") == 0);
    CHECK(observer->nested_boot == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_export == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_await == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_reset == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_completed == 0 && observer->active_accessors_null);
    CHECK(rza_test_context_epoch(ctx) == UINT64_MAX);
    CHECK(rza_test_context_generation(ctx) == generation);
    CHECK(rza_test_context_out_generation(ctx) == out_generation);
    CHECK(rza_test_context_crc(ctx) == 1 && rza_test_context_queue_clear(ctx));
    CHECK(rza_boot(ctx).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(rza_context_reset(ctx).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(rza_write(ctx, 1, 2, (int64_t *)(uintptr_t)1).code ==
        RZA_FAULT_CONTEXT_EXHAUSTED);
    RzaAwaitResult awaited = rza_await(ctx);
    CHECK(awaited.result.code == RZA_FAULT_CONTEXT_EXHAUSTED && awaited.completed == 0);
    CHECK(observer->primary_count == 1 && observer->alternate_count == 0);
    CHECK(rza_frame_field(ctx) == NULL && mediator_is_zero(rza_med_state_m(ctx)));
    CHECK(rza_deref_cell(ctx, observer->saved) == NULL);
    CHECK(rza_arena_alloc(ctx, frame, 8) == NULL);
    use_alternate(observer);
    CHECK(rza_boot(ctx).code == RZA_FAULT_CONTEXT_EXHAUSTED);
    CHECK(observer->alternate_count == 0 && rza_rez3ext_abi() == 6);
    CHECK(read_word(&other->context, 0) == 88 && guards_ok(box) && guards_ok(other));
    return 0;
}

int main(void) {
    static ContextBox first;
    static ContextBox second;
    static ContextBox failed;
    static Observer first_observer;
    static Observer second_observer;
    static Observer failed_observer;
    memset(expected_guard, 0xa5, GUARD_SIZE);
    initialize_box(&first, &first_observer);
    int status = check_ready_and_boot(&first, &first_observer);
    if (status != 0) return status;
    status = check_export_fault(&first, &first_observer);
    if (status != 0) return status;
    status = check_reset_and_isolation(&first, &first_observer, &second, &second_observer);
    if (status != 0) return status;
    status = check_failed_boot(&failed, &failed_observer);
    if (status != 0) return status;
    status = check_drain_reentry(&failed, &failed_observer);
    if (status != 0) return status;
    status = check_exhaustion(&failed, &failed_observer, &second);
    if (status != 0) return status;
    printf("context lifecycle ok\n");
    return 0;
}
