/*
 * The cores' counter (CNTPCT_EL0, CNTVCT_EL0) at 24 MHz, the rate of every Apple device it is read on.
 *
 * tvOS mostly asks for the rate (mach_timebase_info), but CoreAudio has 24 MHz compiled into it in some 25 places: with
 * the Pi's 54 MHz its audio server is 2.25 times off in every time it works out, and no sound plays. The BCM2711 has
 * a prescaler between the crystal and the counter: the rate is the crystal's times the register / 2^31. The firmware
 * leaves it at 1:1. CNTFRQ_EL0 is only a number, which EL3 alone can write, so it goes on saying 54 MHz: what counts is
 * loader_counter_hz here, and the kernel takes the rate from the device tree.
 *
 * The rate that comes out is measured against the system timer, which has the same crystal but its own divider. If it
 * is not 24 MHz (a QEMU without patches/qemu-pi4-timebase.patch, or one on HVF), the register gets its old value back.
 */
#include <stdint.h>

#define PRESCALER       (*(volatile uint32_t *)0xFF800008UL)    /* ARM_LOCAL */
#define SYSTEM_TIMER    (*(volatile uint32_t *)0xFE003004UL)    /* its low word; 1 MHz */
#define CRYSTAL_HZ      54000000ULL
#define WANTED_HZ       24000000ULL

uint64_t loader_counter_hz;

#if !BCM2712
static uint64_t counter(void)
{
    uint64_t value;
    __asm__ volatile("isb; mrs %0, cntpct_el0; isb" : "=r"(value));
    return value;
}

/* The counter's ticks in one ms, from one step of the system timer to another. 0: that timer stands still. */
static uint64_t ticks_in_a_ms(void)
{
    uint64_t start, from;
    uint32_t first = SYSTEM_TIMER, now;

    for (start = counter(); (now = SYSTEM_TIMER) == first;) {
        if (counter() - start > CRYSTAL_HZ / 100) {
            return 0;
        }
    }
    from = counter();
    first = now;
    while (SYSTEM_TIMER - first < 1000) {
    }
    return counter() - from;
}
#endif

uint64_t loader_timebase(uint64_t firmware_hz)
{
    loader_counter_hz = firmware_hz;
#if BCM2712
    return loader_counter_hz;           /* the Pi 5 has no such register at that address */
#else
    if (firmware_hz == WANTED_HZ) {
        return loader_counter_hz;
    }
    uint32_t before = PRESCALER;
    PRESCALER = (uint32_t)(((WANTED_HZ << 31) + CRYSTAL_HZ / 2) / CRYSTAL_HZ);
    __asm__ volatile("dsb sy");
    /* Under emulation the host may stop the machine between two reads: one good ms out of ten is enough. */
    for (int i = 0; i < 10; ++i) {
        uint64_t ticks = ticks_in_a_ms();
        if (ticks > WANTED_HZ / 1000 * 99 / 100 && ticks < WANTED_HZ / 1000 * 101 / 100) {
            loader_counter_hz = WANTED_HZ;
            return loader_counter_hz;
        }
    }
    PRESCALER = before;
    __asm__ volatile("dsb sy");
    return loader_counter_hz;
#endif
}
