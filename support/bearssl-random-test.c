/* Actual PRNG/libkern adapters with host locks and a controlled entropy source. */
#include <sys/wait.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <CommonCrypto/CommonHMAC.h>
#include <kern/locks.h>
#include <prng/random.h>
#include <libkern/crypto/rand.h>
#include <sys/random.h>
#include "bearssl_backend.h"

atomic_uint test_lock_count;
bool test_force_contention;
static const struct cckprng_funcs *api;
static struct cckprng_ctx *cookie;
static int entropy_mode;
static unsigned int entropy_calls;
static uint8_t seed[64], reseed_input[64];
static const uint64_t nonce = 0x12345678;
void test_start_bearssl_prng_start(void);
extern pid_t fork(void);

/* Independent DRBG reference: CommonCrypto HMAC, not BearSSL's HMAC code. */
struct reference { uint8_t k[32], v[32]; };
static void
ref_update(struct reference *r, const void *data, size_t length)
{
	uint8_t input[32 + 1 + 128], output[32];
	assert(length <= 128);
	for (unsigned int round = 0; round < (length ? 2U : 1U); round++) {
		memcpy(input, r->v, 32);
		input[32] = (uint8_t)round;
		if (length) { memcpy(input + 33, data, length); }
		CCHmac(kCCHmacAlgSHA256, r->k, 32, input, 33 + length, output);
		memcpy(r->k, output, 32);
		CCHmac(kCCHmacAlgSHA256, r->k, 32, r->v, 32, output);
		memcpy(r->v, output, 32);
	}
}
static void
ref_init(struct reference *r, const void *data, size_t length)
{
	memset(r->k, 0, 32);
	memset(r->v, 1, 32);
	ref_update(r, data, length);
}
static void
ref_generate(struct reference *r, void *out, size_t length)
{
	uint8_t output[32], *p = out;
	while (length) {
		CCHmac(kCCHmacAlgSHA256, r->k, 32, r->v, 32, output);
		memcpy(r->v, output, 32);
		size_t n = length < 32 ? length : 32;
		memcpy(p, output, n);
		p += n;
		length -= n;
	}
	ref_update(r, NULL, 0);
}

static int32_t
test_entropy(size_t *length, void *out, void *arg)
{
	assert(arg == &entropy_mode);
	entropy_calls++;
	if (entropy_mode > 0) {
		assert(*length >= sizeof(reseed_input));
		memcpy(out, reseed_input, sizeof(reseed_input));
		*length = sizeof(reseed_input);
		return 576;
	}
	*length = 0;
	return entropy_mode;
}

void
register_and_init_prng(struct cckprng_ctx *ctx, const struct cckprng_funcs *functions)
{
	api = functions;
	cookie = ctx;
	assert(api->init && api->init_with_getentropy && api->initgen &&
	    api->reseed && api->refresh && api->generate);
	api->init_with_getentropy(ctx, MAX_CPUS, sizeof(seed), seed,
	    sizeof(nonce), &nonce, test_entropy, &entropy_mode);
	api->initgen(ctx, 0);
	api->reseed(ctx, sizeof(reseed_input), reseed_input);
}

void
read_random(void *out, unsigned int length)
{
	uint8_t *p = out;
	api->refresh(cookie);
	while (length) {
		size_t count = length > CCKPRNG_GENERATE_MAX_NBYTES ? CCKPRNG_GENERATE_MAX_NBYTES : length;
		api->generate(cookie, 0, count, p);
		p += count;
		length -= (unsigned int)count;
	}
}

_Noreturn void panic(const char *format, ...)
{ (void)format; _Exit(99); }

static void
check_invalid(unsigned int which)
{
	pid_t child = fork();
	assert(child >= 0);
	if (child == 0) {
		uint8_t out[257];
		struct bearssl_drbg kmem = {0};
		switch (which) {
		case 0: api->generate(cookie, MAX_CPUS, 32, out); break;
		case 1: api->generate(cookie, 0, sizeof(out), out); break;
		case 2: api->initgen(cookie, 0); break;
		case 3: api->generate(NULL, 0, 32, out); break;
		case 4: crypto_random_uniform(&kmem, 0, (uint64_t *)out); break;
		case 5:
			kmem.requests = BEARSSL_DRBG_RESEED_INTERVAL;
			crypto_random_generate(&kmem, out, 1);
			break;
		}
		_Exit(1);
	}
	int status;
	assert(waitpid(child, &status, 0) == child);
	assert(WIFEXITED(status) && WEXITSTATUS(status) == 99);
}

static void *
worker(void *arg)
{
	unsigned int index = (unsigned int)(uintptr_t)arg;
	uint8_t out[256];
	for (unsigned int i = 0; i < 1000; i++) {
		api->generate(cookie, index, sizeof(out), out);
		if (i % 31 == 0) { api->reseed(cookie, sizeof(out), out); }
		if (i % 17 == 0) { api->refresh(cookie); }
	}
	return NULL;
}

int
main(void)
{
	uint8_t unavailable;
	assert(random_buf(&unavailable, sizeof(unavailable)) == -1);
	for (size_t i = 0; i < sizeof(seed); i++) {
		seed[i] = (uint8_t)i;
		reseed_input[i] = (uint8_t)(255 - i);
	}
	test_start_bearssl_prng_start();
	assert(crypto_init);
	struct reference root, refs[MAX_CPUS];
	ref_init(&root, seed, sizeof(seed));
	ref_update(&root, &nonce, sizeof(nonce));
	static const char label[] = "xnu bearssl kernel prng";
	ref_update(&root, label, sizeof(label));
	uint8_t derived[32], expected[256], actual[256];
	for (unsigned int index = 0; index < MAX_CPUS; index++) {
		if (index) { api->initgen(cookie, index); }
		ref_generate(&root, derived, sizeof(derived));
		ref_init(&refs[index], derived, sizeof(derived));
		ref_update(&refs[index], &index, sizeof(index));
		if (!index) {
			ref_update(&root, reseed_input, sizeof(reseed_input));
			ref_update(&refs[0], reseed_input, sizeof(reseed_input));
		}
		ref_generate(&refs[index], expected, sizeof(expected));
		api->generate(cookie, index, sizeof(actual), actual);
		assert(memcmp(actual, expected, sizeof(actual)) == 0);
	}
	for (entropy_mode = -1; entropy_mode <= 1; entropy_mode++) {
		api->refresh(cookie);
		for (unsigned int i = 0; i < MAX_CPUS; i++) {
			if (entropy_mode > 0) { ref_update(&refs[i], reseed_input, sizeof(reseed_input)); }
			ref_generate(&refs[i], expected, sizeof(expected));
			api->generate(cookie, i, sizeof(actual), actual);
			assert(memcmp(actual, expected, sizeof(actual)) == 0);
		}
	}
	entropy_mode = 0;
	unsigned int calls = entropy_calls;
	test_force_contention = true;
	api->refresh(cookie);
	assert(entropy_calls == calls);
	test_force_contention = false;
	assert(random_buf(actual, sizeof(actual)) == 0);
	struct bearssl_drbg kmem;
	assert(crypto_random_kmem_ctx_size() == sizeof(kmem));
	crypto_random_kmem_init(&kmem);
	unsigned int locks = atomic_load(&test_lock_count);
	uint8_t large[65537];
	crypto_random_generate(&kmem, large, sizeof(large));
	assert(kmem.requests == 2);
	static const uint64_t bounds[] = {1, 2, 3, 17, UINT64_MAX, (UINT64_C(1) << 63) + 1};
	for (size_t b = 0; b < sizeof(bounds) / sizeof(bounds[0]); b++) {
		for (unsigned int i = 0; i < 1000; i++) {
			uint64_t value;
			crypto_random_uniform(&kmem, bounds[b], &value);
			assert(value < bounds[b]);
		}
	}
	assert(atomic_load(&test_lock_count) == locks);
	for (unsigned int i = 0; i < 6; i++) { check_invalid(i); }
	pthread_t threads[MAX_CPUS];
	for (uintptr_t i = 0; i < MAX_CPUS; i++) {
		assert(pthread_create(&threads[i], NULL, worker, (void *)i) == 0);
	}
	for (unsigned int i = 0; i < MAX_CPUS; i++) { assert(pthread_join(threads[i], NULL) == 0); }
	puts("BearSSL random adapter tests passed: reference DRBG, reseed/refresh, 4 generators, 4000 concurrent requests, 6000 bounds, 6 rejection cases, lock-free kmem");
	return 0;
}
