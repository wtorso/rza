#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifndef GENERATED_RZA_HEADER
#error "GENERATED_RZA_HEADER must name the generated header"
#endif
#include GENERATED_RZA_HEADER

#define CALL_COUNT 1024ULL

#if defined(__clang__)
#define CALLS_NO_UNROLL _Pragma("clang loop unroll(disable)")
#elif defined(__GNUC__)
#define CALLS_NO_UNROLL _Pragma("GCC unroll 1")
#else
#define CALLS_NO_UNROLL
#endif

static RzaContext context;

static uint64_t read_state(void) {
    uint64_t *result = rza_deref_cell(&context, rza_med_state_m(&context));
    if (result == NULL) exit(1);
    uint64_t value;
    memcpy(&value, result, sizeof(value));
    return value;
}

void workload_prepare(void) {
    rza_context_init(&context);
    if (rza_rez3ext_abi() != REZ3EXT_ABI) exit(2);
    if (rza_boot(&context).code != RZA_OK) exit(1);
}

#if defined(CALLS_INTERNAL)
uint64_t workload_step(void) {
    if (rza_workload(&context).code != RZA_OK) exit(1);
    return read_state();
}
#elif defined(CALLS_ABI_DIRECT)
uint64_t workload_step(void) {
    if (rza_context_reset(&context).code != RZA_OK) exit(1);
    if (rza_boot(&context).code != RZA_OK) exit(1);
    CALLS_NO_UNROLL
    for (uint64_t iteration = 0; iteration < CALL_COUNT; iteration++) {
        if (rza_work(&context).code != RZA_OK) exit(1);
    }
    return read_state();
}
#elif defined(CALLS_ABI_INDIRECT)
static RzaResult (*volatile work_target)(RzaContext *) = rza_work;

uint64_t workload_step(void) {
    if (rza_context_reset(&context).code != RZA_OK) exit(1);
    if (rza_boot(&context).code != RZA_OK) exit(1);
    CALLS_NO_UNROLL
    for (uint64_t iteration = 0; iteration < CALL_COUNT; iteration++) {
        if (work_target(&context).code != RZA_OK) exit(1);
    }
    return read_state();
}
#else
#error "select CALLS_INTERNAL, CALLS_ABI_DIRECT, or CALLS_ABI_INDIRECT"
#endif

uint32_t workload_backend(void) {
    return 0;
}
