#include <stdio.h>
#include "lib_raise.lib.h"

int main(void) {
    static RzaContext ctx;
    RzaMediator m;
    (void)&rez_decay; (void)&rez_arena_alloc_z; (void)&rez_cell_z;
    (void)&rez_issue_cell; (void)&rez_deref_cell; (void)&rez_cell_bounds;
    (void)&rez_frame_reset; (void)&rez_cav_enter; (void)&rez_i64_add;
    (void)&rez_i64_sub; (void)&rez_i64_mul; (void)&rez_i64_div;
    (void)&rez_i64_mod; (void)&rez_i64_shl; (void)&rez_i64_shr;
    (void)&rez_i64_ushr;
    (void)&rez_i64_cadd; (void)&rez_i64_csub; (void)&rez_i64_cmul;
    (void)&rez_crc32c_u64_fallback; (void)&rez_crc32c_u64;
    (void)&rez_crc32c_hardware;
    rza_context_init(&ctx);
    if (rza_boot(&ctx).code != RZA_OK) return 12;
    if (rza_setup(&ctx).code != RZA_OK) return 13;
    m = rza_med_x_m(&ctx);
    if (m.snapshot.owner != rza_frame_main(&ctx)) return 10;
    if (m.snapshot.home != rza_frame_tmp(&ctx)) return 11;
    printf("owner ok\n");
    return 0;
}
