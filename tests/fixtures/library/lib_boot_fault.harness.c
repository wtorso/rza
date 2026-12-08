#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_boot_fault.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    RzaResult fault = rza_boot(&ctx);
    CHECK(fault.code == RZA_FAULT_ARITHMETIC_OVERFLOW && fault.line == 4);
    printf("fault %u %u\n", fault.code, fault.line);
    RzaResult repeat = rza_boot(&ctx);
    CHECK(repeat.code == RZA_FAULT_ARITHMETIC_OVERFLOW && repeat.line == 4);
    void *cell = rza_deref_cell(&ctx, rza_med_state_m(&ctx));
    CHECK(cell != NULL);
    int64_t value = -1;
    memcpy(&value, cell, sizeof(value));
    CHECK(value == 0);
    printf("repeat %u %lld\n", repeat.code, (long long)value);
    CHECK(rza_context_reset(&ctx).code == RZA_OK);
    RzaResult retried = rza_boot(&ctx);
    CHECK(retried.code == RZA_FAULT_ARITHMETIC_OVERFLOW && retried.line == 4);
    printf("reset %u %u\n", retried.code, retried.line);
    return 0;
}
