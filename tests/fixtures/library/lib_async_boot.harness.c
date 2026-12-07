#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_async_boot.lib.h"

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    if (rza_rez3ext_abi() != 6) return 10;
    if (rza_boot(&ctx).code != RZA_OK) return 14;
    int64_t value = -1;
    memcpy(&value, rza_deref_cell(&ctx, rza_med_x_m(&ctx)), sizeof(value));
    if (value != 0) return 15;
    if (rza_deref_cell(&ctx, rza_med_boot_out_m(&ctx)) != NULL) return 16;
    RzaAwaitResult awaited = rza_await(&ctx);
    if (awaited.result.code != RZA_OK || awaited.completed != 1) return 11;
    memcpy(&value, rza_deref_cell(&ctx, rza_med_x_m(&ctx)), sizeof(value));
    if (value != 1) return 12;
    if (rza_deref_cell(&ctx, rza_med_boot_out_m(&ctx)) == NULL) return 13;
    printf("%lld\n", (long long)value);
    return 0;
}
