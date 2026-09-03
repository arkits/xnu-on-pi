#pragma once
/* Use the real callback ABI, replacing only the registration service. */
#include <corecrypto/cckprng.h>
void register_and_init_prng(struct cckprng_ctx *, const struct cckprng_funcs *);
