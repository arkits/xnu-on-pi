/*
 * Firmware framebuffer for XNU's boot video console.
 *
 * Asks the VideoCore firmware for a linear 32bpp framebuffer through the
 * mailbox property channel (channel 8). QEMU's raspi4b models the same
 * interface (hw/misc/bcm2835_property.c + hw/display/bcm2835_fb.c), and so
 * does the real Pi 4 firmware, which scans the buffer out over HDMI.
 *
 * start.S turns the MMU and data cache on before loader_main, and the
 * VideoCore reads and writes the property buffer straight from DRAM, so the
 * buffer is cleaned to the point of coherency before each call and
 * invalidated after the reply. QEMU has no caches and never needed this; a
 * real Pi 4 does, or the firmware sees a stale buffer and the screen stays on
 * the rainbow splash. The buffer is handed over by its VideoCore bus address
 * (0xC0000000 alias), as Linux does on BCM2711.
 */
#include <stdint.h>
#include <stddef.h>

#define MBOX_BASE        0xFE00B880UL   /* BCM2711 low-peripheral mode */
#define MBOX_READ        0x00
#define MBOX_STATUS      0x18
#define MBOX_WRITE       0x20
#define MBOX_FULL        0x80000000U
#define MBOX_EMPTY       0x40000000U
#define MBOX_CH_PROP     8
#define MBOX_SPINS       10000000U

#define TAG_ALLOCATE     0x00040001U
#define TAG_GET_PITCH    0x00040008U
#define TAG_SET_PHYS_WH  0x00048003U
#define TAG_SET_VIRT_WH  0x00048004U
#define TAG_SET_DEPTH    0x00048005U
#define TAG_SET_PIXORDER 0x00048006U
#define TAG_SET_VOFFSET  0x00048009U

/* All fields 64-bit so Swift can pass a plain 6 x UInt64 tuple. */
struct loader_framebuffer {
    uint64_t physical;
    uint64_t size;
    uint64_t width;
    uint64_t height;
    uint64_t pitch;
    uint64_t depth;
};

/* A whole number of 64-byte cache lines, so nothing else shares them. */
static volatile uint32_t property[48] __attribute__((aligned(64)));

static void dcache_clean_invalidate(const volatile void *start, size_t length)
{
    uintptr_t line = (uintptr_t)start & ~(uintptr_t)63;
    uintptr_t end = (uintptr_t)start + length;
    for (; line < end; line += 64) {
        __asm__ volatile("dc civac, %0" :: "r"(line) : "memory");
    }
    __asm__ volatile("dsb sy" ::: "memory");
}

static inline uint32_t mbox_read(unsigned offset)
{
    uint32_t value = *(volatile uint32_t *)(MBOX_BASE + offset);
    __asm__ volatile("dmb sy" ::: "memory");
    return value;
}

static inline void mbox_write(unsigned offset, uint32_t value)
{
    __asm__ volatile("dsb sy" ::: "memory");
    *(volatile uint32_t *)(MBOX_BASE + offset) = value;
}

static int mbox_call(void)
{
    uint32_t message = ((uint32_t)(uintptr_t)property | 0xC0000000U) | MBOX_CH_PROP;
    uint32_t spins = 0;

    dcache_clean_invalidate(property, sizeof(property));

    while (mbox_read(MBOX_STATUS) & MBOX_FULL) {
        if (++spins > MBOX_SPINS) return 0;
    }
    mbox_write(MBOX_WRITE, message);
    for (;;) {
        spins = 0;
        while (mbox_read(MBOX_STATUS) & MBOX_EMPTY) {
            if (++spins > MBOX_SPINS) return 0;
        }
        if (mbox_read(MBOX_READ) == message) {
            dcache_clean_invalidate(property, sizeof(property));
            return property[1] == 0x80000000U;
        }
    }
}

/* Returns 1 and fills *fb on success, 0 if the firmware refused. */
int loader_framebuffer_init(uint32_t width, uint32_t height,
    struct loader_framebuffer *fb)
{
    unsigned i = 0;

    property[i++] = 0;                  /* total size, filled below */
    property[i++] = 0;                  /* request */

    property[i++] = TAG_SET_PHYS_WH;  property[i++] = 8; property[i++] = 0;
    property[i++] = width;            property[i++] = height;
    property[i++] = TAG_SET_VIRT_WH;  property[i++] = 8; property[i++] = 0;
    property[i++] = width;            property[i++] = height;
    property[i++] = TAG_SET_VOFFSET;  property[i++] = 8; property[i++] = 0;
    property[i++] = 0;                property[i++] = 0;
    property[i++] = TAG_SET_DEPTH;    property[i++] = 4; property[i++] = 0;
    property[i++] = 32;
    property[i++] = TAG_SET_PIXORDER; property[i++] = 4; property[i++] = 0;
    property[i++] = 0;                  /* 0 = BGR: little-endian xRGB words */
    unsigned allocate = i;
    property[i++] = TAG_ALLOCATE;     property[i++] = 8; property[i++] = 0;
    property[i++] = 4096;             property[i++] = 0;
    unsigned pitch = i;
    property[i++] = TAG_GET_PITCH;    property[i++] = 4; property[i++] = 0;
    property[i++] = 0;
    property[i++] = 0;                  /* end tag */
    property[0] = i * 4;

    if (!mbox_call()) return 0;

    uint32_t bus = property[allocate + 3];
    uint32_t size = property[allocate + 4];
    if (bus == 0 || size == 0) return 0;

    fb->physical = bus & 0x3FFFFFFFU;   /* VideoCore bus address -> ARM physical */
    fb->size = size;
    fb->width = property[5];
    fb->height = property[6];
    fb->depth = property[20];
    fb->pitch = property[pitch + 3];
    if (fb->depth != 32 || fb->pitch < fb->width * 4) return 0;

    /* Clear to black so stale VRAM is not shown before XNU draws. */
    volatile uint32_t *pixels = (volatile uint32_t *)(uintptr_t)fb->physical;
    for (uint64_t p = 0; p < (uint64_t)fb->pitch / 4 * fb->height; p++) {
        pixels[p] = 0;
    }
    /* Push the zeros to DRAM: the scanout reads DRAM, and a dirty line
     * evicted after XNU starts drawing would overwrite its text. */
    dcache_clean_invalidate(pixels, (size_t)fb->pitch * fb->height);
    return 1;
}

/* Board revision (tag 0x00010002); 0 if the firmware does not answer. */
uint32_t loader_board_revision(void)
{
    property[0] = 7 * 4;
    property[1] = 0;
    property[2] = 0x00010002U; property[3] = 4; property[4] = 0;
    property[5] = 0;
    property[6] = 0;
    if (!mbox_call()) return 0;
    return property[5];
}
