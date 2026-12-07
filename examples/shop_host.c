#include <stdint.h>
#include "build/shop.h"

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    if (rza_rez3ext_abi() != 6) return 1;
    if (rza_boot(&ctx).code != RZA_OK) return 4;
    RzaAwaitResult awaited = rza_await(&ctx);
    if (awaited.result.code != RZA_OK || awaited.completed != 0) return 2;
    if (rza_deref_cell(&ctx, rza_med_cart_m(&ctx)) != NULL) return 3;
    return 0;
}
