#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "lib_typed.lib.h"

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    if (rza_rez3ext_abi() != 6) return 10;
    if (rza_boot(&ctx).code != RZA_OK) return 15;
    if (rza_setup(&ctx).code != RZA_OK) return 16;
    RzaMediator mediator = rza_med_entries_m(&ctx);
    if (mediator.snapshot.size != 32) return 11;
    void *cell = rza_deref_cell(&ctx, mediator);
    if (cell == NULL) return 12;
    int64_t key = 0;
    int64_t value = 0;
    memcpy(&key, cell, 8);
    memcpy(&value, (char *)cell + 8, 8);
    if (key != 11) return 13;
    if (value != 7) return 14;
    printf("lib typed ok\n");
    return 0;
}
