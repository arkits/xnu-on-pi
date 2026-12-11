/* Extra XNU boot-args chosen at build time: make BOOTARGS="-v foo=1". */
#include <stddef.h>
#ifndef LOADER_EXTRA_BOOTARGS
#define LOADER_EXTRA_BOOTARGS ""
#endif
static const char extra[] = LOADER_EXTRA_BOOTARGS;
const unsigned char *loader_extra_bootargs(void) { return (const unsigned char *)extra; }
long loader_extra_bootargs_length(void) { return (long)sizeof(extra) - 1; }
