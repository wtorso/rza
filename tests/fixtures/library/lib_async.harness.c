#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_async.lib.h"

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    if (rza_rez3ext_abi() != 6) return 10;
    if (rza_boot(&ctx).code != RZA_OK) return 17;
    RzaMediator pending = rza_med_out_m(&ctx);
    if (pending.snapshot.cell != NULL) return 11;
    if (rza_bump(&ctx).code != RZA_OK) return 18;
    if (rza_deref_cell(&ctx, pending) != NULL) return 16;
    RzaMediator completed = rza_med_out_m(&ctx);
    if (completed.snapshot.cell != NULL) return 12;
    RzaAwaitResult awaited = rza_await(&ctx);
    if (awaited.result.code != RZA_OK || awaited.completed != 1) return 13;
    completed = rza_med_out_m(&ctx);
    if (completed.snapshot.cell == NULL) return 23;
    int64_t value = -1;
    memcpy(&value, rza_deref_cell(&ctx, rza_med_x_m(&ctx)), sizeof(value));
    if (value != 1) return 14;
    int64_t out_value = -1;
    memcpy(&out_value, rza_deref_cell(&ctx, completed), sizeof(out_value));
    if (out_value != 0) return 15;
    printf("%lld\n", (long long)value);
    if (rza_bump(&ctx).code != RZA_OK) return 19;
    if (rza_deref_cell(&ctx, completed) != NULL) return 20;
    RzaMediator republished = rza_med_out_m(&ctx);
    if (republished.snapshot.cell != NULL) return 21;
    awaited = rza_await(&ctx);
    if (awaited.result.code != RZA_OK || awaited.completed != 1) return 24;
    republished = rza_med_out_m(&ctx);
    if (republished.snapshot.cell == NULL) return 25;
    memcpy(&out_value, rza_deref_cell(&ctx, republished), sizeof(out_value));
    if (out_value != 0) return 22;
    return 0;
}
