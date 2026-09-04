/* Exercise the actual XNU-to-BearSSL adapters against CommonCrypto. */
#include <stddef.h>
#include <CommonCrypto/CommonDigest.h>
#include <libkern/crypto/sha1.h>
#include <libkern/crypto/md5.h>
#include <libkern/crypto/sha2.h>
#include <stdio.h>
#include <string.h>

typedef union {
	MD5_CTX md5;
	SHA1_CTX sha1;
	SHA256_CTX sha256;
	SHA384_CTX sha384;
	SHA512_CTX sha512;
} digest_context;

static void init5(void *ctx) { MD5Init(ctx); }
static void update5(void *ctx, const void *data, size_t len) { MD5Update(ctx, data, (unsigned int)len); }
static void final5(void *out, void *ctx) { MD5Final(out, ctx); }
static void init1(void *ctx) { SHA1Init(ctx); }
static void update1(void *ctx, const void *data, size_t len) { SHA1Update(ctx, data, len); }
static void final1(void *out, void *ctx) { SHA1Final(out, ctx); }
#define ADAPTER(bits) \
	static void init##bits(void *ctx) { SHA##bits##_Init(ctx); } \
	static void update##bits(void *ctx, const void *data, size_t len) { SHA##bits##_Update(ctx, data, len); } \
	static void final##bits(void *out, void *ctx) { SHA##bits##_Final(out, ctx); }
ADAPTER(256)
ADAPTER(384)
ADAPTER(512)

int
main(void)
{
	static const struct {
		const char *name;
		size_t size;
		void (*init)(void *);
		void (*update)(void *, const void *, size_t);
		void (*final)(void *, void *);
		unsigned char *(*reference)(const void *, CC_LONG, unsigned char *);
	} algorithms[] = {
		{ "MD5", 16, init5, update5, final5, CC_MD5 },
		{ "SHA-1", 20, init1, update1, final1, CC_SHA1 },
		{ "SHA-256", 32, init256, update256, final256, CC_SHA256 },
		{ "SHA-384", 48, init384, update384, final384, CC_SHA384 },
		{ "SHA-512", 64, init512, update512, final512, CC_SHA512 },
	};
	static const size_t lengths[] = {
		0, 1, 55, 56, 63, 64, 65, 111, 112, 127, 128, 129, 1000, 4096, 4097,
	};
	static const size_t chunks[] = { 1, 7, 64, 129 };
	unsigned char input[4098], expected[64], actual[64];
	unsigned int checks = 0;

	for (size_t i = 0; i < sizeof(input); i++) {
		input[i] = (unsigned char)(i * 37 + 11);
	}
	for (size_t a = 0; a < sizeof(algorithms) / sizeof(algorithms[0]); a++) {
		for (size_t l = 0; l < sizeof(lengths) / sizeof(lengths[0]); l++) {
			size_t length = lengths[l];
			for (size_t c = 0; c < sizeof(chunks) / sizeof(chunks[0]); c++) {
				digest_context contexts[2];
				digest_context *ctx = &contexts[0];
				unsigned int active = 0;
				algorithms[a].init(ctx);
				algorithms[a].update(ctx, input, 0);
				for (size_t offset = 0; offset < length;) {
					size_t count = length - offset;
					if (count > chunks[c]) {
						count = chunks[c];
					}
					algorithms[a].update(ctx, input + offset, count);
					/* Copy a live context: no hidden self-pointers are allowed. */
					active ^= 1;
					digest_context *copy = &contexts[active];
					memcpy(copy, ctx, sizeof(*copy));
					memset(ctx, 0, sizeof(*ctx));
					ctx = copy;
					offset += count;
				}
				for (unsigned int pass = 0; pass < 3; pass++) {
					if (pass == 2) {
						algorithms[a].update(ctx, input + length, 1);
					}
					algorithms[a].reference(input, (CC_LONG)(length + (pass == 2)), expected);
					memset(actual, 0xa5, sizeof(actual));
					algorithms[a].final(actual, ctx);
					if (memcmp(actual, expected, algorithms[a].size) != 0) {
						fprintf(stderr, "%s failed: length=%zu chunk=%zu pass=%u\n",
						    algorithms[a].name, length, chunks[c], pass);
						return 1;
					}
					for (size_t i = algorithms[a].size; i < sizeof(actual); i++) {
						if (actual[i] != 0xa5) { return 1; }
					}
					checks++;
				}
			}
		}
	}
	printf("%u XNU/BearSSL digest adapter checks passed\n", checks);
	return 0;
}
