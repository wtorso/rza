#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_value.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

static uint32_t callback_count;
static uint32_t callback_fault;
static uint32_t callback_line;
static uint32_t callback_reentry;
static uint32_t callback_unchanged;
static char callback_operation[64];

static int64_t read_word(RzaContext *ctx, uint64_t offset) {
    int64_t value = INT64_MIN;
    void *cell = rza_deref_cell(ctx, rza_med_state_m(ctx));
    if (cell != NULL) memcpy(&value, (char *)cell + offset, sizeof(value));
    return value;
}

static int write_word(RzaContext *ctx, uint64_t offset, int64_t value) {
    void *cell = rza_deref_cell(ctx, rza_med_state_m(ctx));
    CHECK(cell != NULL);
    memcpy((char *)cell + offset, &value, sizeof(value));
    return 0;
}

bool rza_test_value_queue_clear(RzaContext *ctx);
void rza_test_value_stale_pending_2(RzaContext *ctx);
void rza_test_value_stale_head(RzaContext *ctx);

static void on_diagnostic(RzaDiagnostic diagnostic, void *context) {
    RzaContext *ctx = context; if (ctx == NULL) return;
    int64_t nested_result = -606;
    RzaResult nested = rza_add(ctx, 40, 2, &nested_result);
    callback_count++;
    callback_fault = diagnostic.fault;
    callback_line = diagnostic.line;
    callback_reentry = nested.code;
    if (nested_result == -606) callback_unchanged++;
    snprintf(callback_operation, sizeof(callback_operation), "%s",
        diagnostic.operation == NULL ? "" : diagnostic.operation);
}

static int check_basic_calls(RzaContext *ctx) {
    int64_t add_result = -101;
    RzaResult status = rza_add(ctx, 40, 2, &add_result);
    CHECK(status.code == RZA_OK && add_result == 42);
    printf("add %u %lld\n", status.code, (long long)add_result);
    int64_t discard_guard = -202;
    status = rza_add(ctx, 1, 2, NULL);
    CHECK(status.code == RZA_OK && discard_guard == -202);
    printf("discard %u %lld\n", status.code, (long long)discard_guard);
    int64_t word = 40;
    status = rza_add(ctx, word, 2, &word);
    CHECK(status.code == RZA_OK && word == 42);
    printf("alias %u %lld\n", status.code, (long long)word);
    return 0;
}

static int check_immediate_fault(RzaContext *ctx) {
    CHECK(write_word(ctx, 0, -7) == 0);
    CHECK(write_word(ctx, 8, -8) == 0);
    CHECK(write_word(ctx, 16, -9) == 0);
    int64_t fault_result = -303;
    RzaResult status = rza_fail(ctx, 0, &fault_result);
    CHECK(status.code == RZA_FAULT_ARITHMETIC_OVERFLOW && status.line == 25);
    CHECK(fault_result == -303 && read_word(ctx, 0) == 0);
    CHECK(read_word(ctx, 8) == -8 && read_word(ctx, 16) == -9);
    CHECK(rza_test_value_queue_clear(ctx) && !rza_frame_fail(ctx)->alive);
    CHECK(rza_deref_cell(ctx, rza_med_completed_out_m(ctx)) == NULL);
    CHECK(rza_deref_cell(ctx, rza_med_failing_out_m(ctx)) == NULL);
    CHECK(rza_deref_cell(ctx, rza_med_cancelled_out_m(ctx)) == NULL);
    CHECK(callback_count == 1 && callback_unchanged == 1);
    CHECK(callback_fault == status.code && callback_line == status.line);
    CHECK(callback_reentry == RZA_FAULT_ENTRY_STATE);
    CHECK(strcmp(callback_operation, "arithmetic overflow") == 0);
    printf("fault %u %u %lld 0 -8 -9 0 0\n", status.code, status.line,
        (long long)fault_result);
    int64_t retry_result = -404;
    status = rza_add(ctx, 40, 2, &retry_result);
    CHECK(status.code == RZA_OK && retry_result == 42);
    printf("retry %u %lld\n", status.code, (long long)retry_result);
    return 0;
}

static int check_drain_fault(RzaContext *ctx) {
    CHECK(write_word(ctx, 0, -17) == 0);
    CHECK(write_word(ctx, 8, -18) == 0);
    CHECK(write_word(ctx, 16, -19) == 0);
    int64_t drain_result = -505;
    RzaResult status = rza_fail(ctx, 1, &drain_result);
    CHECK(status.code == RZA_OK && drain_result == 42);
    CHECK(read_word(ctx, 0) == 1 && read_word(ctx, 8) == -18);
    CHECK(read_word(ctx, 16) == -19 && !rza_test_value_queue_clear(ctx));
    CHECK(!rza_frame_fail(ctx)->alive);
    CHECK(rza_deref_cell(ctx, rza_med_completed_out_m(ctx)) == NULL);
    CHECK(rza_deref_cell(ctx, rza_med_failing_out_m(ctx)) == NULL);
    CHECK(rza_deref_cell(ctx, rza_med_cancelled_out_m(ctx)) == NULL);
    RzaAwaitResult awaited = rza_await(ctx);
    CHECK(awaited.completed == 1 && awaited.result.line == 15);
    CHECK(awaited.result.code == RZA_FAULT_ARITHMETIC_OVERFLOW);
    CHECK(drain_result == 42 && read_word(ctx, 0) == 1);
    CHECK(read_word(ctx, 8) == 11 && read_word(ctx, 16) == -19);
    CHECK(rza_test_value_queue_clear(ctx) && !rza_frame_fail(ctx)->alive);
    CHECK(rza_deref_cell(ctx, rza_med_completed_out_m(ctx)) != NULL);
    CHECK(rza_deref_cell(ctx, rza_med_failing_out_m(ctx)) == NULL);
    CHECK(rza_deref_cell(ctx, rza_med_cancelled_out_m(ctx)) == NULL);
    CHECK(callback_count == 2 && callback_unchanged == 2);
    CHECK(callback_fault == awaited.result.code && callback_line == awaited.result.line);
    CHECK(callback_reentry == RZA_FAULT_ENTRY_STATE);
    printf("drain %u %u %lld 1 11 -19 0 0\n", awaited.result.code,
        awaited.result.line, (long long)drain_result);
    int64_t retry_result = -707;
    status = rza_add(ctx, 40, 2, &retry_result);
    CHECK(status.code == RZA_OK && retry_result == 42);
    printf("drain-retry %u %lld\n", status.code, (long long)retry_result);
    printf("reentry %u %u %u\n", callback_reentry, callback_count,
        callback_unchanged);
    return 0;
}

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    static_assert(REZ3EXT_ABI == 6);
    static_assert(sizeof(RezCellMed) == 56);
    CHECK(rza_rez3ext_abi() == 6);
    CHECK(rza_boot(&ctx).code == RZA_OK);
    rza_set_diagnostic_handler(&ctx, on_diagnostic, &ctx);
    int status = check_basic_calls(&ctx);
    if (status != 0) return status;
    status = check_immediate_fault(&ctx);
    if (status != 0) return status;
    status = check_drain_fault(&ctx);
    if (status != 0) return status;
    printf("abi %u %llu\n", REZ3EXT_ABI, (unsigned long long)sizeof(RezCellMed));
    return 0;
}
