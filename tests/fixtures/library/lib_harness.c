/* lib_harness.c — harness for lib_hello.rza (--emit-lib): calls exported
 * entry points of the generated library. Expected output: "42\nharness done".
 */
#include <stdio.h>
#include "rez3ext.h"

extern RzaResult rza_boot(void);
extern RzaResult rza_greet(void);

int main(void) {
    if (rza_boot().code != RZA_OK) return 10;
    if (rza_greet().code != RZA_OK) return 11;
    printf("harness done\n");
    return 0;
}
