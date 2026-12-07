/* lib_harness.c — harness for lib_hello.rza (--emit-lib): calls exported
 * entry points of the generated library. Expected output: "42\nharness done".
 */
#include <stdio.h>
#include "lib_hello.lib.h"

int main(void) {
    static RzaContext ctx;
    rza_context_init(&ctx);
    if (rza_boot(&ctx).code != RZA_OK) return 10;
    if (rza_greet(&ctx).code != RZA_OK) return 11;
    printf("harness done\n");
    return 0;
}
