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
 * One property-channel call, bounded by a 2 s deadline overall (the old
 * spin counts could loop forever on a stream of foreign replies). Writes
 * wait on mailbox 1's status, reads on mailbox 0's, as Linux does.
 */
#define MBOX1_STATUS 0x38

/*
 * Bring-up trace on the ACT LED during the framebuffer request: before each
 * step, N short blinks, a pause, then the LED stays on while the step runs.
 * If the loader freezes, the last group counted names the step.
 */
#ifndef LOADER_LED_TRACE
#define LOADER_LED_TRACE 0
#endif
static int led_trace;
void loader_led(int on);
static void led_step(int n);

static int mbox_call(void)
{
    uint32_t message = ((uint32_t)(uintptr_t)property | 0xC0000000U) | MBOX_CH_PROP;
    uint64_t deadline = ticks_now() + 2000 * ticks_per_ms();

    led_step(1);
    deadline = ticks_now() + 2000 * ticks_per_ms();
    dcache_clean_invalidate(property, sizeof(property));

    /* Drop stale replies left from the firmware's own use. */
    while (!(mbox_read(MBOX_STATUS) & MBOX_EMPTY)) {
        (void)mbox_read(MBOX_READ);
        if (ticks_now() > deadline) return 0;
    }
    led_step(2);
    deadline = ticks_now() + 2000 * ticks_per_ms();
    while (mbox_read(MBOX1_STATUS) & MBOX_FULL) {
        if (ticks_now() > deadline) return 0;
    }
    led_step(3);
    deadline = ticks_now() + 2000 * ticks_per_ms();
    mbox_write(MBOX_WRITE, message);
    for (;;) {
        while (mbox_read(MBOX_STATUS) & MBOX_EMPTY) {
            if (ticks_now() > deadline) return 0;
        }
        if (mbox_read(MBOX_READ) == message) {
            led_step(4);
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

    led_trace = LOADER_LED_TRACE;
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

    int answered = mbox_call();
    led_trace = 0;
    if (!answered) return 0;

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

    led_trace = LOADER_LED_TRACE;
    led_step(5);
    /* Clear to black so stale VRAM is not shown before XNU draws. */
    volatile uint32_t *pixels = (volatile uint32_t *)(uintptr_t)fb->physical;
    for (uint64_t p = 0; p < (uint64_t)fb->pitch / 4 * fb->height * pages; p++) {
        pixels[p] = 0xFF000000U;     /* opaque black */
    }
    /* Push the zeros to DRAM: the scanout reads DRAM, and a dirty line
     * evicted after XNU starts drawing would overwrite its text. */
    led_step(6);
    dcache_clean_invalidate(pixels, (size_t)fb->pitch * fb->height * pages);
    led_step(7);
    led_trace = 0;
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
 * Boot diagnostics a real Pi 4 can show without a serial cable.
 *
 * The green ACT LED is GPIO 42 on the Pi 4 (active high), driven straight
 * from the GPIO block, no firmware involved:
 *   5 quick even blinks      the loader started
 *   then off                 asking the firmware for the framebuffer
 *   then steady on           framebuffer up; the loader is working
 *   then off again           the loader handed over to XNU
 *   fast blinking            the firmware refused the framebuffer (halted)
 *   double blinks            a loader error (message on the screen)
 *   3 short + 1 long         the loader took an exception
 * Once the framebuffer is up, everything the loader writes to the UART is
 * also drawn on it, in white on dark blue, with XNU's 8x16 ISO font.
 */
#include "../xnu/osfmk/console/iso_font.c"

#define GPIO_BASE   0xFE200000UL
#define GPFSEL4     0x10
#define GPSET1      0x20
#define GPCLR1      0x2C
#define ACT_LED_BIT (42 - 32)
/* Opaque: the Pi 4 HVS honours the top byte as alpha (QEMU ignores it). */
#define CON_FG      0xFFFFFFFFU
#define CON_BG      0xFF102850U

static volatile uint32_t *con_pixels;
static uint32_t con_stride, con_cols, con_rows, con_col, con_row;

void loader_led(int on)
{
#if !BCM2712
    volatile uint32_t *gpio = (volatile uint32_t *)GPIO_BASE;
    uint32_t sel = gpio[GPFSEL4 / 4];
    sel = (sel & ~(7U << 6)) | (1U << 6);       /* GPIO 42: output */
    gpio[GPFSEL4 / 4] = sel;
    gpio[(on ? GPSET1 : GPCLR1) / 4] = 1U << ACT_LED_BIT;
#else
    (void)on;
#endif
}

static void delay_ms(uint32_t ms)
{
    uint64_t start = ticks_now(), ticks = ticks_per_ms() * ms;
    while (ticks_now() - start < ticks) {
    }
}

static void blink(int count, uint32_t on_ms, uint32_t off_ms)
{
    for (int i = 0; i < count; i++) {
        loader_led(1); delay_ms(on_ms);
        loader_led(0); delay_ms(off_ms);
    }
}

static void led_step(int n)
{
    if (!led_trace) return;
    loader_led(0);
    delay_ms(1000);
    blink(n, 200, 300);
    delay_ms(700);
    loader_led(1);
}

/* Loader start: five quick blinks (1.5 s), evenly spaced;
 * then off while the framebuffer is requested. */
void loader_led_hello(void)
{
    blink(5, 150, 150);
    loader_led(0);
}

/* A loader error: double blinks, repeating. */
void loader_led_error_forever(void)
{
    for (;;) {
        blink(2, 150, 150);
        delay_ms(1200);
    }
}

void loader_led_blink_forever(uint32_t period_ms)
{
    for (;;) {
        loader_led(1); delay_ms(period_ms / 2);
        loader_led(0); delay_ms(period_ms / 2);
    }
}

static void con_fill_row(uint32_t row)
{
    volatile uint32_t *line = con_pixels + (uint64_t)row * 16 * con_stride;
    for (uint64_t p = 0; p < (uint64_t)16 * con_stride; p++) line[p] = CON_BG;
    dcache_clean_invalidate(line, (size_t)16 * con_stride * 4);
}

void loader_console_attach(uint64_t physical, uint32_t width, uint32_t height, uint32_t pitch)
{
    con_pixels = (volatile uint32_t *)(uintptr_t)physical;
    con_stride = pitch / 4;
    con_cols = width / 8;
    con_rows = height / 16;
    con_col = con_row = 0;
    for (uint32_t r = 0; r < con_rows; r++) con_fill_row(r);
}

void loader_console_putc(uint8_t c)
{
    if (!con_pixels) return;
    if (c == '\r') { con_col = 0; return; }
    if (c == '\n' || con_col >= con_cols) {
        con_col = 0;
        con_row = (con_row + 1) % con_rows;
        con_fill_row(con_row);              /* wrap to the top, clearing as it goes */
        if (c == '\n') return;
    }
    const unsigned char *glyph = &iso_font[c * 16];
    volatile uint32_t *cell = con_pixels + (uint64_t)con_row * 16 * con_stride + con_col * 8;
    for (int y = 0; y < 16; y++) {
        volatile uint32_t *px = cell + (uint64_t)y * con_stride;
        for (int x = 0; x < 8; x++) px[x] = (glyph[y] >> x) & 1 ? CON_FG : CON_BG;
        dcache_clean_invalidate(px, 32);
    }
    con_col++;
}

#define UART_DR 0xFE201000UL
#define UART_FR 0xFE201018UL

static void raw_putc(char c)
{
    if (c == '\n') raw_putc('\r');
    while (*(volatile uint32_t *)UART_FR & (1U << 5)) {
    }
    *(volatile uint32_t *)UART_DR = (uint8_t)c;
    loader_console_putc((uint8_t)c);
}

static void raw_puts(const char *s) { while (*s) raw_putc(*s++); }

static void raw_hex(uint64_t v)
{
    raw_puts("0x");
    for (int shift = 60; shift >= 0; shift -= 4) raw_putc("0123456789abcdef"[(v >> shift) & 15]);
}

/* start.S's vectors: any exception in the loader ends here, never returns. */
void loader_exception(uint64_t esr, uint64_t elr, uint64_t far, uint64_t vector)
{
    raw_puts("\nloader: exception, vector "); raw_hex(vector);
    raw_puts(" ESR "); raw_hex(esr);
    raw_puts(" ELR "); raw_hex(elr);
    raw_puts(" FAR "); raw_hex(far); raw_puts("\n");
    for (;;) {
        blink(3, 150, 250);
        blink(1, 800, 1500);
    }
}
