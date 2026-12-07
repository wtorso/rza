#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "protocol_input.h"
#ifndef GENERATED_RZA_HEADER
#error "GENERATED_RZA_HEADER must name the generated header"
#endif
#include GENERATED_RZA_HEADER

static RzaContext context;

void workload_prepare(void) {
    rza_context_init(&context);
    if (rza_rez3ext_abi() != REZ3EXT_ABI) exit(2);
    if (rza_boot(&context).code != RZA_OK) exit(1);
    uint8_t *input = rza_deref_cell(&context, rza_med_input_m(&context));
    uint64_t *control = rza_deref_cell(&context, rza_med_control_m(&context));
    if (input == NULL || control == NULL) exit(1);
    *control = protocol_build_input(input, PROTOCOL_VARIANT);
}

uint64_t workload_step(void) {
    if (rza_process(&context).code != RZA_OK) exit(1);
    uint64_t *result = rza_deref_cell(&context, rza_med_result_m(&context));
    if (result == NULL) exit(1);
    uint64_t value;
    memcpy(&value, result, sizeof(value));
    return value;
}

uint32_t workload_backend(void) {
    static RezContext runtime = { .next_generation = 1, .crc32c_hw = -1 };
    return rez_crc32c_hardware(&runtime) ? 1U : 0U;
}
