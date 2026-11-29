// CLI macOS de la sonde : même code que l'app, pour vérifier la sonde là où le résultat
// est connu (fexdarwin réserve ~127 Tio sur macOS arm64).
#include <stdio.h>
#include <stdlib.h>

#include "vaprobe.h"

int main(void)
{
    char *r = vp_run_report();
    if (!r) return 1;
    fputs(r, stdout);
    free(r);
    return 0;
}
