#include <stdint.h>
#include <stdio.h>
#include "lib_sync_fault.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    RzaResult result = rza_boot(&ctx);
    CHECK(result.code == RZA_FAULT_ARITHMETIC_OVERFLOW && result.line == 5);
    CHECK(rza_deref_cell(&ctx, rza_med_out_m(&ctx)) == NULL);
    printf("fault %u %u\n", result.code, result.line);
    return 0;
}
