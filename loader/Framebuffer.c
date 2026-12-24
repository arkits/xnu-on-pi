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
#define MBOX1_STATUS     0x38
#define MBOX_WRITE       0x20
#define MBOX_FULL        0x80000000U
#define MBOX_EMPTY       0x40000000U
#define MBOX_CH_PROP     8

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

/* The screen, for loader_console_putc(). */
static volatile uint32_t *con_pixels;
static uint32_t con_stride, con_cols, con_rows, con_col, con_row;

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

static uint64_t ticks_now(void)
{
    uint64_t now;
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(now));
    return now;
}

static uint64_t ticks_per_ms(void)
{
    uint64_t freq;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
    return freq ? freq / 1000 : 54000;          /* Pi 4: 54 MHz */
}

/*
 * One property-channel call, within 2 s overall. Writes wait on mailbox 1's
 * status, reads on mailbox 0's, as Linux does.
 */
static int mbox_call(void)
{
    uint32_t message = ((uint32_t)(uintptr_t)property | 0xC0000000U) | MBOX_CH_PROP;
    uint64_t deadline = ticks_now() + 2000 * ticks_per_ms();

    dcache_clean_invalidate(property, sizeof(property));

    /* Drop stale replies left from the firmware's own use. */
    while (!(mbox_read(MBOX_STATUS) & MBOX_EMPTY)) {
        (void)mbox_read(MBOX_READ);
        if (ticks_now() > deadline) return 0;
    }
    while (mbox_read(MBOX1_STATUS) & MBOX_FULL) {
        if (ticks_now() > deadline) return 0;
    }
    mbox_write(MBOX_WRITE, message);
    for (;;) {
        while (mbox_read(MBOX_STATUS) & MBOX_EMPTY) {
            if (ticks_now() > deadline) return 0;
        }
        if (mbox_read(MBOX_READ) == message) {
            dcache_clean_invalidate(property, sizeof(property));
            return property[1] == 0x80000000U;
        }
        if (ticks_now() > deadline) return 0;
    }
}

/*
 * Returns the number of pages and fills *fb on success, 0 if the firmware refused.
 * PAGES screens one under the other are asked for (a "virtual" framebuffer that tall, of
 * which the firmware shows the part at the "virtual offset": the first). The kernel draws a
 * frame into a page that is not shown and has the firmware show that one
 * (MiniIOMobileFramebuffer). If the firmware gives no such framebuffer, fewer pages are asked for.
 */
static int framebuffer_init(uint32_t width, uint32_t height, uint32_t pages,
    struct loader_framebuffer *fb);

int loader_framebuffer_init(uint32_t width, uint32_t height, uint32_t pages,
    struct loader_framebuffer *fb)
{
    /* (as many as it gives: QEMU's model of the firmware stops at 2560 rows, two pages of 1080) */
    for (; pages > 1; pages--) {
        int got = framebuffer_init(width, height, pages, fb);

        if (got != 0) return got;
    }
    return framebuffer_init(width, height, 1, fb);
}

static int framebuffer_init(uint32_t width, uint32_t height, uint32_t pages,
    struct loader_framebuffer *fb)
{
    unsigned i = 0;

    property[i++] = 0;                  /* total size, filled below */
    property[i++] = 0;                  /* request */

    property[i++] = TAG_SET_PHYS_WH;  property[i++] = 8; property[i++] = 0;
    property[i++] = width;            property[i++] = height;
    property[i++] = TAG_SET_VIRT_WH;  property[i++] = 8; property[i++] = 0;
    property[i++] = width;            property[i++] = height * pages;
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
    /* every page asked for must be there: as wide and as tall as said, and in the memory given */
    if (property[10] != width || property[11] != height * pages ||
        (uint64_t)fb->pitch * fb->height * pages > size) {
        if (pages > 1) return 0;
    }

    /* Clear to black so stale VRAM is not shown before XNU draws. */
    volatile uint32_t *pixels = (volatile uint32_t *)(uintptr_t)fb->physical;
    for (uint64_t p = 0; p < (uint64_t)fb->pitch / 4 * fb->height * pages; p++) {
        pixels[p] = 0xFF000000U;     /* opaque black */
    }
    /* Push the zeros to DRAM: the scanout reads DRAM, and a dirty line
     * evicted after XNU starts drawing would overwrite its text. */
    dcache_clean_invalidate(pixels, (size_t)fb->pitch * fb->height * pages);
    con_pixels = pixels;
    con_stride = (uint32_t)(fb->pitch / 4);
    con_cols = (uint32_t)(fb->width / 8);
    con_rows = (uint32_t)(fb->height / 16);
    return (int)pages;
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

/*
 * When the loader fails (an error of its own, or an exception): its message goes
 * to the UART and, through here, to the screen in XNU's 8x16 font; then the
 * green ACT LED blinks for good, the only sign left if there is no framebuffer.
 * A boot that goes well shows none of this.
 */
#include "../xnu/osfmk/console/iso_font.c"

void loader_console_putc(uint8_t c)
{
    if (c == '\r') { con_col = 0; return; }
    if (c == '\n' || con_col >= con_cols) { con_col = 0; con_row++; }
    if (c == '\n' || con_row >= con_rows) return;      /* (no screen: no rows) */
    volatile uint32_t *px = con_pixels + (uint64_t)con_row * 16 * con_stride + con_col++ * 8;
    for (int y = 0; y < 16; y++, px += con_stride) {
        /* opaque: the Pi 4 HVS honours the top byte as alpha (QEMU ignores it) */
        for (int x = 0; x < 8; x++) px[x] = (iso_font[c * 16 + y] >> x) & 1 ? 0xFFFFFFFFU : 0xFF000000U;
        dcache_clean_invalidate(px, 32);
    }
}

#if !BCM2712
/* The Pi 4's ACT LED is GPIO 42, active high. */
#define GPIO_BASE   0xFE200000UL
#define GPFSEL4     0x10
#define GPSET1      0x20
#define GPCLR1      0x2C

void loader_led_blink_forever(void)
{
    volatile uint32_t *gpio = (volatile uint32_t *)GPIO_BASE;
    gpio[GPFSEL4 / 4] = (gpio[GPFSEL4 / 4] & ~(7U << 6)) | (1U << 6);      /* output */
    for (int on = 1;; on = !on) {
        uint64_t start = ticks_now();
        gpio[(on ? GPSET1 : GPCLR1) / 4] = 1U << (42 - 32);
        while (ticks_now() - start < 250 * ticks_per_ms()) {
        }
    }
}
#endif
