// O Swift 6.3 com SDK 26 importa como obrigatória uma função de checagem de versão que o
// SDK não garante existir no Swift do macOS 10.15. Sem ela, o app fecharia ao criar a janela.
// Definida aqui, a ligação é resolvida dentro do próprio app. Só repassa à função original,
// presente desde o primeiro Swift do sistema; a parte "variant" vale apenas para Mac Catalyst.
#include "CatalinaSupport.h"
#include <stdbool.h>

extern bool original(long major, long minor, long patch) __asm("_$ss26_stdlib_isOSVersionAtLeastyBi1_Bw_BwBwtF");

__attribute__((visibility("hidden"), used))
bool replacement(long major, long minor, long patch, long vMajor, long vMinor, long vPatch)
    __asm("_$ss042_stdlib_isOSVersionAtLeastOrVariantVersiondE0yBi1_Bw_BwBwBwBwBwtF");

bool replacement(long major, long minor, long patch, long vMajor, long vMinor, long vPatch) {
    return original(major, minor, patch);
}
