#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifndef GENERATED_RZA_HEADER
#error "GENERATED_RZA_HEADER must name the generated header"
#endif
#include GENERATED_RZA_HEADER

#if defined(ASYNC_SINGLE)
#define ASYNC_BOOT_COUNT 1024ULL
#elif defined(ASYNC_QUEUE)
#define ASYNC_BOOT_COUNT 128ULL
#else
#error "select ASYNC_SINGLE or ASYNC_QUEUE"
#endif

#if defined(__clang__)
#define ASYNC_NO_UNROLL _Pragma("clang loop unroll(disable)")
#elif defined(__GNUC__)
#define ASYNC_NO_UNROLL _Pragma("GCC unroll 1")
#else
#define ASYNC_NO_UNROLL
#endif

static RzaContext context;

static uint64_t read_cell(RezCellMed mediator) {
    uint64_t *cell = rza_deref_cell(&context, mediator);
    if (cell == NULL) exit(1);
    uint64_t value;
    memcpy(&value, cell, sizeof(value));
    return value;
}

void workload_prepare(void) {
    rza_context_init(&context);
    if (rza_rez3ext_abi() != REZ3EXT_ABI) exit(2);
    if (rza_boot(&context).code != RZA_OK) exit(1);
}

uint64_t workload_step(void) {
    uint64_t digest = 0;
    ASYNC_NO_UNROLL
    for (uint64_t iteration = 0; iteration < ASYNC_BOOT_COUNT; iteration++) {
        if (rza_context_reset(&context).code != RZA_OK) exit(1);
        if (rza_boot(&context).code != RZA_OK) exit(1);
        if (rza_work(&context).code != RZA_OK) exit(1);
        digest += read_cell(rza_med_state_m(&context));
        digest += read_cell(rza_med_completed_m(&context));
    }
    return digest;
}

uint32_t workload_backend(void) {
    return 0;
}
