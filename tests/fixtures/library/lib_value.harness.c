#ifndef GENERATED_RZA
#error "GENERATED_RZA must name the generated source"
#endif
#include GENERATED_RZA
#include <stdio.h>
#include <string.h>

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

RzaResult rza_add(int64_t a, int64_t b, int64_t *result);
RzaResult rza_fail(int64_t a, int64_t *result);

static uint32_t callback_count;
static uint32_t callback_fault;
static uint32_t callback_line;
static uint32_t callback_reentry;
static uint32_t callback_unchanged;
static char callback_operation[64];

static int64_t read_word(uint64_t offset) {
    int64_t value = INT64_MIN;
    void *cell = rza_deref_cell(rza_med_state_m());
    if (cell != NULL) memcpy(&value, (char *)cell + offset, sizeof(value));
    return value;
}

static int write_word(uint64_t offset, int64_t value) {
    void *cell = rza_deref_cell(rza_med_state_m());
    CHECK(cell != NULL);
    memcpy((char *)cell + offset, &value, sizeof(value));
    return 0;
}

static bool queue_clear(void) {
    RzaContext *ctx = &g_rza_default_context;
    return ctx->g_async.count == 0 && ctx->g_async.head == 0 &&
        !ctx->ac_pending_1 && !ctx->ac_pending_2 && !ctx->ac_pending_3;
}

static void on_diagnostic(RzaDiagnostic diagnostic, void *context) {
    if (context != NULL) return;
    int64_t nested_result = -606;
    RzaResult nested = rza_add(40, 2, &nested_result);
    callback_count++;
    callback_fault = diagnostic.fault;
    callback_line = diagnostic.line;
    callback_reentry = nested.code;
    if (nested_result == -606) callback_unchanged++;
    snprintf(callback_operation, sizeof(callback_operation), "%s",
        diagnostic.operation == NULL ? "" : diagnostic.operation);
}

static int check_basic_calls(void) {
    int64_t add_result = -101;
    RzaResult status = rza_add(40, 2, &add_result);
    CHECK(status.code == RZA_OK && add_result == 42);
    printf("add %u %lld\n", status.code, (long long)add_result);
    int64_t discard_guard = -202;
    status = rza_add(1, 2, NULL);
    CHECK(status.code == RZA_OK && discard_guard == -202);
    printf("discard %u %lld\n", status.code, (long long)discard_guard);
    int64_t word = 40;
    status = rza_add(word, 2, &word);
    CHECK(status.code == RZA_OK && word == 42);
    printf("alias %u %lld\n", status.code, (long long)word);
    return 0;
}

static int check_immediate_fault(void) {
    CHECK(write_word(0, -7) == 0);
    CHECK(write_word(8, -8) == 0);
    CHECK(write_word(16, -9) == 0);
    int64_t fault_result = -303;
    RzaResult status = rza_fail(0, &fault_result);
    CHECK(status.code == RZA_FAULT_ARITHMETIC_OVERFLOW && status.line == 25);
    CHECK(fault_result == -303 && read_word(0) == 0);
    CHECK(read_word(8) == -8 && read_word(16) == -9);
    CHECK(queue_clear() && !rza_frame_fail()->alive);
    CHECK(rza_deref_cell(rza_med_completed_out_m()) == NULL);
    CHECK(rza_deref_cell(rza_med_failing_out_m()) == NULL);
    CHECK(rza_deref_cell(rza_med_cancelled_out_m()) == NULL);
    CHECK(callback_count == 1 && callback_unchanged == 1);
    CHECK(callback_fault == status.code && callback_line == status.line);
    CHECK(callback_reentry == RZA_FAULT_ENTRY_STATE);
    CHECK(strcmp(callback_operation, "arithmetic overflow") == 0);
    printf("fault %u %u %lld 0 -8 -9 0 0\n", status.code, status.line,
        (long long)fault_result);
    int64_t retry_result = -404;
    status = rza_add(40, 2, &retry_result);
    CHECK(status.code == RZA_OK && retry_result == 42);
    printf("retry %u %lld\n", status.code, (long long)retry_result);
    return 0;
}

static int check_drain_fault(void) {
    CHECK(write_word(0, -17) == 0);
    CHECK(write_word(8, -18) == 0);
    CHECK(write_word(16, -19) == 0);
    int64_t drain_result = -505;
    RzaResult status = rza_fail(1, &drain_result);
    CHECK(status.code == RZA_FAULT_ARITHMETIC_OVERFLOW && status.line == 15);
    CHECK(drain_result == -505 && read_word(0) == 1);
    CHECK(read_word(8) == 11 && read_word(16) == -19);
    CHECK(queue_clear() && !rza_frame_fail()->alive);
    CHECK(rza_deref_cell(rza_med_completed_out_m()) != NULL);
    CHECK(rza_deref_cell(rza_med_failing_out_m()) == NULL);
    CHECK(rza_deref_cell(rza_med_cancelled_out_m()) == NULL);
    CHECK(callback_count == 2 && callback_unchanged == 2);
    CHECK(callback_fault == status.code && callback_line == status.line);
    CHECK(callback_reentry == RZA_FAULT_ENTRY_STATE);
    RzaAwaitResult awaited = rza_await();
    CHECK(awaited.completed == 0 && awaited.result.code == RZA_OK);
    printf("drain %u %u %lld 1 11 -19 0 0\n", status.code, status.line,
        (long long)drain_result);
    int64_t retry_result = -707;
    status = rza_add(40, 2, &retry_result);
    CHECK(status.code == RZA_OK && retry_result == 42);
    printf("drain-retry %u %lld\n", status.code, (long long)retry_result);
    printf("reentry %u %u %u\n", callback_reentry, callback_count,
        callback_unchanged);
    return 0;
}

int main(void) {
    static_assert(REZ3EXT_ABI == 5);
    static_assert(sizeof(RezCellMed) == 56);
    CHECK(rza_rez3ext_abi() == 5);
    CHECK(rza_boot().code == RZA_OK);
    rza_set_diagnostic_handler(on_diagnostic, NULL);
    int status = check_basic_calls();
    if (status != 0) return status;
    status = check_immediate_fault();
    if (status != 0) return status;
    status = check_drain_fault();
    if (status != 0) return status;
    printf("abi %u %llu\n", REZ3EXT_ABI, (unsigned long long)sizeof(RezCellMed));
    return 0;
}
