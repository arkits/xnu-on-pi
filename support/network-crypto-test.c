/* Check the networking provider's AES-CBC and fragmented HMAC against the host. */
#include <bearssl_block.h>
#include <bearssl_hmac.h>
#include <CommonCrypto/CommonCryptor.h>
#include <CommonCrypto/CommonHMAC.h>
#include <stdio.h>
#include <string.h>

int main(void)
{
    unsigned char key[80], message[1024], actual[20], expected[20];
    for (unsigned i = 0; i < sizeof(key); ++i) key[i] = i * 17 + 3;
    for (unsigned i = 0; i < sizeof(message); ++i) message[i] = i * 29 + 7;
    for (unsigned offset = 0; offset < 32; ++offset) {
        br_aes_ct_cbcenc_keys ctx;
        unsigned char iv[16] = {0};
        size_t written = 0;
        memcpy(actual, message + offset, 16);
        br_aes_ct_cbcenc_init(&ctx, key + offset, 16);
        br_aes_ct_cbcenc_run(&ctx, iv, actual, 16);
        if (CCCrypt(kCCEncrypt, kCCAlgorithmAES, 0, key + offset, 16, NULL,
                    message + offset, 16, expected, sizeof(expected), &written) ||
            written != 16 || memcmp(actual, expected, 16)) return 1;
    }
    const size_t lengths[] = {0, 1, 63, 64, 65, 1000};
    const size_t keys[] = {1, 16, 64, 80};
    for (unsigned k = 0; k < sizeof(keys) / sizeof(keys[0]); ++k) {
        for (unsigned n = 0; n < sizeof(lengths) / sizeof(lengths[0]); ++n) {
            br_hmac_key_context kc;
            br_hmac_context ctx;
            br_hmac_key_init(&kc, &br_sha1_vtable, key, keys[k]);
            br_hmac_init(&ctx, &kc, 0);
            for (size_t offset = 0; offset < lengths[n];) {
                size_t count = lengths[n] - offset;
                if (count > 13) count = 13;
                br_hmac_update(&ctx, message + offset, count);
                offset += count;
            }
            br_hmac_out(&ctx, actual);
            CCHmac(kCCHmacAlgSHA1, key, keys[k], message, lengths[n], expected);
            if (memcmp(actual, expected, 20)) return 1;
        }
    }
    puts("network crypto PASS: 32 AES-128 cookie blocks, 24 fragmented HMAC-SHA1 cases");
    return 0;
}
