/* Register/FIFO fault injection against the production protocol and boot reader. */
#include <arm64/bcm_rng200.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint32_t regs[10], data[128];
static unsigned available, consumed, fail_after;
static uint64_t ticks;
static unsigned status_checks;
uint32_t entropy_test_read(void *unused, unsigned offset)
{
    (void)unused;
    if (offset == 0x18) {
        status_checks++;
        return regs[6] | (fail_after && consumed >= fail_after ? 0x20U : 0);
    }
    if (offset == 0x24) return available - consumed;
    if (offset == 0x20) { assert(consumed < available); return data[consumed++]; }
    return regs[offset / 4];
}
void entropy_test_write(void *unused, unsigned offset, uint32_t value)
{
    (void)unused;
    if (offset == 0x18) regs[6] &= ~value;
    else regs[offset / 4] = value;
}
uint64_t entropy_test_counter(void) { return ticks++; }
extern int loader_random_seed(uint64_t, uint8_t *);
static struct bcm_rng200 fresh(void)
{
    memset(regs, 0, sizeof(regs));
    ticks = consumed = available = status_checks = fail_after = 0;
    regs[0] = 0xabcd1fff;
    for (unsigned i = 0; i < 128; ++i) data[i] = 0x13579bdfU + i;
    struct bcm_rng200 r = {.read = entropy_test_read, .write = entropy_test_write};
    bcm_rng200_reset(&r);
    assert(regs[0] == 0xabcd0001 && !(regs[1] & 1) && !(regs[2] & 1));
    return r;
}
static void expect_zero(const void *value, unsigned length)
{
    const unsigned char *p = value;
    for (unsigned i = 0; i < length; ++i) assert(p[i] == 0);
}
int main(void)
{
    struct bcm_rng200 r = fresh(); uint32_t out[4];
    memset(out, 0xa5, sizeof(out));
    assert(bcm_rng200_block(&r, out) == 0 && consumed == 0);
    available = 2;
    assert(bcm_rng200_block(&r, out) == 0 && consumed == 2 && out[0] == 0xa5a5a5a5);
    available = 4;
    assert(bcm_rng200_block(&r, out) == 1 && !memcmp(out, data, sizeof(out)));
    expect_zero(r.partial, sizeof(r.partial));
    available = 8; memcpy(data + 4, data, 16);
    assert(bcm_rng200_block(&r, out) == -1 && !(regs[0] & 0x1fff));
    assert(bcm_rng200_block(&r, out) == -1);
    expect_zero(r.partial, sizeof(r.partial)); expect_zero(r.previous, sizeof(r.previous));
    const uint32_t faults[] = {0x20, 0x80000000};
    for (unsigned i = 0; i < 2; ++i) {
        r = fresh(); available = 4; regs[6] = faults[i];
        assert(bcm_rng200_block(&r, out) == -1 && consumed == 0);
    }
    r = fresh(); available = 4; fail_after = 4;
    assert(bcm_rng200_block(&r, out) == -1); /* fault latched by final FIFO pop */
    for (unsigned i = 0; i < 2; ++i) {
        r = fresh(); available = 4; memset(data, i ? 0xff : 0, 16);
        assert(bcm_rng200_block(&r, out) == -1);
    }
    uint8_t seed[256];
    r = fresh(); (void)r; available = 68;
    assert(loader_random_seed(0, seed) == 1 && consumed == 68);
    assert(!memcmp(seed, data + 4, sizeof(seed))); /* first block discarded */
    r = fresh(); available = 12; memset(seed, 0xa5, sizeof(seed));
    assert(loader_random_seed(0, seed) == 0 && ticks <= 1002);
    expect_zero(seed, sizeof(seed));
    r = fresh(); available = 68; fail_after = 32;
    assert(loader_random_seed(0, seed) == 0); expect_zero(seed, sizeof(seed));
    r = fresh(); available = 68; memcpy(data + 4, data, 16);
    assert(loader_random_seed(0, seed) == 0); expect_zero(seed, sizeof(seed));
    puts("RNG200 tests PASS: reset, partial FIFO, health faults, stuck output, exact seed, timeout and erasure");
}
