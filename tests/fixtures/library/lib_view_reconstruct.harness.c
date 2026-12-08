#include <stdint.h>
#include <stdio.h>
#include "lib_view_reconstruct.lib.h"

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    CHECK(rza_boot(&ctx).code == RZA_OK);
    CHECK(rza_bump(&ctx).code == RZA_OK);
    CHECK(rza_update_view(&ctx).code == RZA_OK);
    RzaMediator initial = rza_med_tail_m(&ctx);
    CHECK(initial.snapshot.size == 4 && rza_deref_cell(&ctx, initial) != NULL);
    int64_t *control = rza_deref_cell(&ctx, rza_med_control_m(&ctx));
    CHECK(control != NULL);
    *control = -1;
    RzaResult bad = rza_update_view(&ctx);
    CHECK(bad.code == RZA_FAULT_VIEW && bad.line == 16);
    RzaResult next = rza_bump(&ctx);
    CHECK(next.code == RZA_OK);
    RzaMediator restored = rza_med_tail_m(&ctx);
    CHECK(restored.snapshot.size == 4 && rza_deref_cell(&ctx, restored) != NULL);
    CHECK(rza_deref_cell(&ctx, rza_med_out_m(&ctx)) != NULL);
    printf("bad %u next %u size %llu\n", bad.code, next.code,
        (unsigned long long)restored.snapshot.size);
    return 0;
}
