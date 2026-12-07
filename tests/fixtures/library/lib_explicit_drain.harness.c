#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "lib_explicit_drain.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

typedef struct {
    RzaContext *primary;
    RzaContext *other;
    uint32_t diagnostics;
    uint32_t activity;
    uint32_t nested_export;
    uint32_t nested_await;
    uint32_t nested_reset;
    uint64_t nested_completed;
    int64_t nested_result;
    int64_t other_result;
} Observer;

uint32_t rza_test_explicit_queue_count(RzaContext *ctx);
uint32_t rza_test_explicit_activity(RzaContext *ctx);
bool rza_test_explicit_queue_clear(RzaContext *ctx);
int rza_test_explicit_fifo(RzaContext *ctx);

static int64_t read_word(RzaContext *ctx, uint64_t offset) {
    int64_t value = INT64_MIN;
    void *cell = rza_deref_cell(ctx, rza_med_state_m(ctx));
    if (cell != NULL) memcpy(&value, (char *)cell + offset, sizeof(value));
    return value;
}

static void on_diagnostic(RzaDiagnostic diagnostic, void *user) {
    (void)diagnostic;
    Observer *observer = user;
    observer->diagnostics++;
    observer->activity = rza_test_explicit_activity(observer->primary);
    observer->nested_export = rza_leaf(observer->primary, 77,
        &observer->nested_result).code;
    RzaAwaitResult awaited = rza_await(observer->primary);
    observer->nested_await = awaited.result.code;
    observer->nested_completed = awaited.completed;
    observer->nested_reset = rza_context_reset(observer->primary).code;
    observer->other_result = -606;
    RzaResult other = rza_leaf(observer->other, 88, &observer->other_result);
    if (other.code != RZA_OK) observer->other_result = INT64_MIN;
}

static int check_boot_and_locality(RzaContext *a, RzaContext *b) {
    CHECK(rza_boot(a).code == RZA_OK && rza_boot(b).code == RZA_OK);
    CHECK(rza_test_explicit_queue_count(a) == 2);
    CHECK(rza_test_explicit_queue_count(b) == 2);
    CHECK(read_word(a, 0) == 0 && read_word(a, 8) == 0);
    CHECK(read_word(b, 0) == 0 && read_word(b, 8) == 0);
    CHECK(rza_deref_cell(a, rza_med_boot_first_out_m(a)) == NULL);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 2);
    CHECK(read_word(a, 0) == 1 && read_word(a, 8) == 2);
    CHECK(rza_deref_cell(a, rza_med_boot_first_out_m(a)) != NULL);
    CHECK(rza_deref_cell(a, rza_med_boot_second_out_m(a)) != NULL);
    CHECK(rza_test_explicit_queue_clear(a));
    CHECK(rza_test_explicit_queue_count(b) == 2);
    CHECK(read_word(b, 0) == 0 && read_word(b, 8) == 0);
    return 0;
}

static int check_value_publication(RzaContext *a, RzaContext *b) {
    int64_t result = 42;
    RzaResult status = rza_outer(a, result, &result);
    CHECK(status.code == RZA_OK && result == 42);
    CHECK(read_word(a, 16) == 0 && read_word(a, 24) == 0);
    CHECK(rza_test_explicit_queue_count(a) == 2);
    CHECK(!rza_frame_outer(a)->alive && !rza_frame_leaf(a)->alive);
    CHECK(rza_deref_cell(a, rza_med_outer_out_m(a)) == NULL);
    CHECK(rza_deref_cell(a, rza_med_leaf_out_m(a)) == NULL);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 2);
    CHECK(read_word(a, 16) == 42 && read_word(a, 24) == 42);
    CHECK(rza_test_explicit_queue_count(b) == 2);
    return 0;
}

static int check_discarded_return(RzaContext *a) {
    CHECK(rza_leaf(a, 7, NULL).code == RZA_OK);
    CHECK(read_word(a, 16) == 42 && rza_test_explicit_queue_count(a) == 1);
    CHECK(!rza_frame_leaf(a)->alive);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 1);
    CHECK(read_word(a, 16) == 7 && rza_test_explicit_queue_clear(a));
    return 0;
}

static int check_immediate_fault(RzaContext *a, RzaContext *b) {
    int64_t canary = -808;
    RzaResult status = rza_fail_after_queue(a, 13, &canary);
    CHECK(status.code == RZA_FAULT_ARITHMETIC_OVERFLOW && canary == -808);
    CHECK(read_word(a, 56) == 0 && read_word(a, 16) == 7);
    CHECK(rza_test_explicit_queue_clear(a) && !rza_frame_fail_after_queue(a)->alive);
    CHECK(rza_test_explicit_queue_count(b) == 2 && read_word(b, 16) == 0);
    return 0;
}

static int check_drain_reentry(RzaContext *a, RzaContext *b, Observer *observer) {
    observer->primary = a;
    observer->other = b;
    observer->nested_result = -707;
    rza_set_diagnostic_handler(a, on_diagnostic, observer);
    int64_t canary = -909;
    RzaResult status = rza_drain_fault(a, 42, &canary);
    CHECK(status.code == RZA_FAULT_DIVISION && canary == -909);
    CHECK(read_word(a, 32) == 42 && read_word(a, 40) == 0);
    CHECK(rza_test_explicit_queue_clear(a) && !rza_frame_drain_fault(a)->alive);
    CHECK(observer->diagnostics == 1 && observer->activity == RZA_CONTEXT_DRAINING);
    CHECK(observer->nested_export == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_await == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_reset == RZA_FAULT_ENTRY_STATE);
    CHECK(observer->nested_completed == 0 && observer->nested_result == -707);
    CHECK(observer->other_result == 88 && read_word(b, 16) == 0);
    CHECK(rza_test_explicit_queue_count(b) == 3);
    CHECK(rza_test_explicit_activity(a) == RZA_CONTEXT_IDLE);
    return 0;
}

static int check_enqueue_during_drain(RzaContext *a) {
    CHECK(rza_fifo(a).code == RZA_OK && rza_test_explicit_queue_count(a) == 3);
    CHECK(rza_test_explicit_fifo(a) == 0);
    RzaAwaitResult awaited = rza_await(a);
    CHECK(awaited.result.code == RZA_OK && awaited.completed == 4);
    CHECK(read_word(a, 48) == 1243 && rza_test_explicit_queue_clear(a));
    CHECK(rza_deref_cell(a, rza_med_fifo_three_out_m(a)) != NULL);
    return 0;
}

static int check_reset_cancellation(RzaContext *a, RzaContext *b) {
    CHECK(rza_leaf(a, 99, NULL).code == RZA_OK);
    CHECK(rza_test_explicit_queue_count(a) == 1 && read_word(a, 16) == 7);
    CHECK(rza_context_reset(a).code == RZA_OK && rza_test_explicit_queue_clear(a));
    CHECK(rza_test_explicit_queue_count(b) == 3 && read_word(b, 16) == 0);
    CHECK(rza_context_reset(b).code == RZA_OK && rza_test_explicit_queue_clear(b));
    return 0;
}

int main(void) {
    static RzaContext a;
    static RzaContext b;
    static Observer observer;
    rza_context_init(&a);
    rza_context_init(&b);
    int status = check_boot_and_locality(&a, &b);
    if (status != 0) return status;
    status = check_value_publication(&a, &b);
    if (status != 0) return status;
    status = check_discarded_return(&a);
    if (status != 0) return status;
    status = check_immediate_fault(&a, &b);
    if (status != 0) return status;
    status = check_drain_reentry(&a, &b, &observer);
    if (status != 0) return status;
    status = check_enqueue_during_drain(&a);
    if (status != 0) return status;
    return check_reset_cancellation(&a, &b);
}
