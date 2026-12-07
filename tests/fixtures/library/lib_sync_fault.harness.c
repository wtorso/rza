#include <stdint.h>
#include <stdio.h>
#include "lib_sync_fault.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

int main(void) {
    RzaResult result = rza_boot();
    CHECK(result.code == RZA_FAULT_ARITHMETIC_OVERFLOW && result.line == 5);
    CHECK(rza_deref_cell(rza_med_out_m()) == NULL);
    printf("fault %u %u\n", result.code, result.line);
    return 0;
}
