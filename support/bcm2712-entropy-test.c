#define BCM_ENTROPY_HOST_TEST 1
#include "../xnu/osfmk/arm64/bcm2712_entropy.c"
#include <stdarg.h>

static uint32_t registers[10], fifo[128];
static unsigned available, consumed;
static jmp_buf failure;
static const char *panic_message;
__attribute__((noreturn)) void panic(const char *message, ...)
{
    panic_message = message;
    longjmp(failure, 1);
}
vm_offset_t ml_io_map(vm_offset_t address, vm_size_t size)
{
    assert(address == 0x107d208000ULL && size == 0x28);
    return 1;
}
uint32_t entropy_test_read(void *cookie, unsigned offset)
{
    (void)cookie;
    if (offset == 0x24) return available - consumed;
    if (offset == 0x20) { assert(consumed < available); return fifo[consumed++]; }
    return registers[offset / 4];
}
void entropy_test_write(void *cookie, unsigned offset, uint32_t value)
{ (void)cookie; registers[offset / 4] = value; }
static void reset(void)
{
    (void)rng_group;
    memset(&rng, 0, sizeof(rng)); memset(pending, 0, sizeof(pending));
    memset(registers, 0, sizeof(registers)); registers[0] = 1;
    used = consumed = available = 0; next_read = interval = empty_since = batches = 0;
    lock_busy = false; ready = false; test_time = 1; panic_message = NULL;
    for (unsigned i = 0; i < 128; ++i) fifo[i] = 0x98765432U + i;
}
int main(void)
{
    uint8_t seed[64]; memset(seed, 0xa5, sizeof(seed));
    reset(); assert(!bcm2712_entropy_read(seed));
    bcm2712_entropy_start();
    lock_busy = true; assert(!bcm2712_entropy_read(seed)); lock_busy = false;
    available = 8;
    assert(!bcm2712_entropy_read(seed) && used == 32 && seed[0] == 0xa5);
    available = 16;
    assert(bcm2712_entropy_read(seed) && !memcmp(seed, fifo, 64));
    assert(bcm2712_entropy_batches() == 1);
    for (unsigned i = 0; i < sizeof(pending); ++i) assert(pending[i] == 0);
    available = 32;
    assert(!bcm2712_entropy_read(seed) && consumed == 16);
    test_time += NSEC_PER_SEC;
    assert(bcm2712_entropy_read(seed) && !memcmp(seed, fifo + 16, 64));
    assert(bcm2712_entropy_batches() == 2);
    reset(); registers[6] = 0x20;
    if (!setjmp(failure)) { bcm2712_entropy_start(); assert(0); }
    assert(strstr(panic_message, "loader state"));
    reset(); bcm2712_entropy_start(); registers[6] = 0x80000000;
    if (!setjmp(failure)) { bcm2712_entropy_read(seed); assert(0); }
    assert(strstr(panic_message, "health failure") && !lock_busy && !(registers[0] & 1));
    reset(); bcm2712_entropy_start();
    assert(!bcm2712_entropy_read(seed)); test_time += 6ULL * NSEC_PER_SEC;
    if (!setjmp(failure)) { bcm2712_entropy_read(seed); assert(0); }
    assert(strstr(panic_message, "stalled") && !lock_busy && !(registers[0] & 1));
    puts("BCM2712 runtime entropy tests PASS: readiness, contention, partial batches, rate limit, health failure and stall");
}
