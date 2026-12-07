/* lib_abort_harness.c — exercise runtime cascade abort.
 * Expected output: "1\n2\n2\n" (second worker: cascade body skipped). */
#include <stdint.h>
#include <stdio.h>
#include "lib_abort.lib.h"

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    if (rza_boot(&ctx).code != RZA_OK) return 11;
    if (rza_setup(&ctx).code != RZA_OK) return 12;
    if (rza_worker(&ctx).code != RZA_OK) return 13;
    if (rza_killer(&ctx).code != RZA_OK) return 14;
    if (rza_worker(&ctx).code != RZA_OK) return 15;
    if (rza_arena_alloc(&ctx, rza_frame_tmp(&ctx), 0) != NULL) return 10;
    return 0;
}
