#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifndef GENERATED_RZA_HEADER
#error "GENERATED_RZA_HEADER must name the generated header"
#endif
#include GENERATED_RZA_HEADER

static RzaContext context;

void workload_prepare(void) {
    static const uint8_t pattern[] = "abc=12;#x=4;z=9;";
    rza_context_init(&context);
    if (rza_rez3ext_abi() != REZ3EXT_ABI) exit(2);
    if (rza_boot(&context).code != RZA_OK) exit(1);
    uint8_t *data = rza_deref_cell(&context, rza_med_input_m(&context));
    if (data == NULL) exit(1);
    for (size_t i = 0; i < 4096; i++) data[i] = pattern[i % 16];
}

uint64_t workload_step(void) {
    if (rza_parse(&context).code != RZA_OK) exit(1);
    uint64_t *result = rza_deref_cell(&context, rza_med_result_m(&context));
    if (result == NULL) exit(1);
    uint64_t value;
    memcpy(&value, result, sizeof(value));
    return value;
}

uint32_t workload_backend(void) {
    return 0;
}
