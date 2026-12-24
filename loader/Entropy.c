#include <stdint.h>
#include <stddef.h>
#include <arm64/bcm_rng200.h>

#ifdef ENTROPY_HOST_TEST
uint32_t entropy_test_read(void *, unsigned);
void entropy_test_write(void *, unsigned, uint32_t);
uint64_t entropy_test_counter(void);
#define rng_read entropy_test_read
#define rng_write entropy_test_write
#define counter entropy_test_counter
#else
static uint32_t rng_read(void *cookie, unsigned offset)
{
    __asm__ volatile("dmb sy" ::: "memory");
    uint32_t value = *(volatile uint32_t *)((uintptr_t)cookie + offset);
    __asm__ volatile("dmb sy" ::: "memory");
    return value;
}
static void rng_write(void *cookie, unsigned offset, uint32_t value)
{
    *(volatile uint32_t *)((uintptr_t)cookie + offset) = value;
    __asm__ volatile("dsb sy" ::: "memory");
}
extern uint64_t loader_counter_hz;      /* Timebase.c */
static uint64_t counter(void)
{
    uint64_t value;
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(value));
    return value;
}

#endif

/* One second total, including warmup. Never substitute timer data or a constant. */
int loader_random_seed(uint64_t address, uint8_t *seed)
{
    struct bcm_rng200 rng = {.cookie = (void *)(uintptr_t)address, .read = rng_read, .write = rng_write};
    uint32_t block[4] = {0};
    uint64_t frequency;
#ifdef ENTROPY_HOST_TEST
    frequency = 1000;
#else
    frequency = loader_counter_hz;
#endif
    unsigned used = 0;
    bool discard = true;
    uint64_t start = counter();
    bcm_rng200_reset(&rng);
    while (frequency && counter() - start < frequency) {
        int status = bcm_rng200_block(&rng, block);
        if (status < 0) break;
        if (!status) continue;
        if (discard) { discard = false; continue; }
        for (unsigned i = 0; i < 16; ++i) seed[used++] = ((uint8_t *)block)[i];
        if (used == 256) break;
    }
    bool complete = used == 256;
    if (!complete) {
        bcm_rng200_enable(&rng, false);
        for (unsigned i = 0; i < 256; ++i) ((volatile uint8_t *)seed)[i] = 0;
    }
    for (unsigned i = 0; i < sizeof(rng); ++i) ((volatile uint8_t *)&rng)[i] = 0;
    for (unsigned i = 0; i < sizeof(block); ++i) ((volatile uint8_t *)block)[i] = 0;
    return complete;
}
