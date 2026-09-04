.section .text.boot, "ax"

#if BCM2712
// Emit one raw PL011 byte while the MMU is off. These markers delimit the
// retained PSCI trampoline before XNU has a secondary CPU console context.
.macro pi5_uart_mark value
    movz x12, #0x1000
    movk x12, #0x7d00, lsl #16
    movk x12, #0x0010, lsl #32
.Lpi5_uart_wait_\@:
    ldr w13, [x12, #0x18]
    tbnz w13, #5, .Lpi5_uart_wait_\@
    mov w13, #\value
    str w13, [x12]
.endm
#endif

.global _start
.type _start, %function
_start:
    msr daifset, #0xf
#if BCM2712
    mov x14, xzr
#endif
    mrs x3, mpidr_el1
#if BCM2712
    // A76 core number is Aff1. Firmware holds secondary CPUs in PSCI.
    ubfx x3, x3, #8, #8
    cbnz x3, .Lpark
#else
    and x3, x3, #0xff
    cbnz x3, .Lpi4_secondary
#endif
    mov x20, x0                  // Firmware FDT, preserved across EL transition.
    mrs x21, CurrentEL
    adr x9, .Lprimary_el1
    b .Lto_el1

#if !BCM2712
.Lpi4_secondary:
    mov x4, #0xd8
    add x4, x4, x3, lsl #3
1:
    ldar x9, [x4]
    cbnz x9, .Lto_el1
    wfe
    b 1b
#endif

// PSCI CPU_ON enters a secondary at EL2 when EL2 is available. x0 carries
// XNU's physical low-reset-vector address as the PSCI context value.
.global psci_secondary_entry
.type psci_secondary_entry, %function
psci_secondary_entry:
    msr daifset, #0xf
    mov x9, x0
#if BCM2712
    mov x14, #1
    pi5_uart_mark 0x50           // P: PSCI entered the retained trampoline.
#endif
    b .Lto_el1
.size psci_secondary_entry, . - psci_secondary_entry

.global psci_secondary_entry_address
.type psci_secondary_entry_address, %function
psci_secondary_entry_address:
    adr x0, psci_secondary_entry
    ret
.size psci_secondary_entry_address, . - psci_secondary_entry_address

// Enter x9 at EL1h with the MMU off. This also serves QEMU's secondary CPUs.
.Lto_el1:
    mrs x11, CurrentEL
    cmp x11, #8
    b.eq 1f
    cmp x11, #4
    b.ne .Lpark
    msr spsel, #1
#if BCM2712
    cbz x14, 2f
    pi5_uart_mark 0x45           // E: secondary is executing at EL1.
2:
#endif
    br x9
1:
    mov x11, #(1 << 31)          // HCR_EL2.RW; no virtualization or SMC trap.
    msr hcr_el2, x11
    mov x11, #3
    msr cnthctl_el2, x11
    msr cntvoff_el2, xzr
    msr cptr_el2, xzr
    ldr x11, =0x30d00800         // SCTLR_EL1 RES1 bits, MMU/caches off.
    msr sctlr_el1, x11
    mov x11, #0x3c5
    msr spsr_el2, x11
#if BCM2712
    cbz x14, 2f
    adr x11, .Lpi5_secondary_el1
    msr elr_el2, x11
    b 3f
2:
#endif
    msr elr_el2, x9
3:
    isb
    eret

#if BCM2712
.Lpi5_secondary_el1:
    pi5_uart_mark 0x45           // E: EL2-to-EL1 transition completed.
    br x9
#endif

.Lprimary_el1:
    ldr x1, =__bss_start
    ldr x2, =__bss_end
1:
    cmp x1, x2
    b.hs 2f
    str xzr, [x1], #8
    b 1b
2:
    ldr x1, =__stack_top
    mov sp, x1
    mov x1, #(3 << 20)          // Permit Swift's FP/SIMD instructions.
    msr cpacr_el1, x1

    // One L1 table: 39-bit identity VA, 1 GiB blocks. First 8 GiB is
    // Normal RAM; all other blocks are Device, PXN, UXN. On Pi 4 the
    // 3-4 GiB block contains peripherals instead of RAM.
    ldr x1, =loader_l1
    mov x2, #0
3:
    lsl x3, x2, #30
    ldr x4, =0x0060000000000405 // Device-nGnRE, AF, PXN, UXN, block.
    cmp x2, #8
    b.hs 4f
#if !BCM2712
    cmp x2, #3
    b.eq 4f
#endif
    ldr x4, =0x0040000000000701 // Normal WB, inner shareable, AF, UXN.
4:
    orr x3, x3, x4
    str x3, [x1, x2, lsl #3]
    add x2, x2, #1
    cmp x2, #512
    b.lo 3b
    dsb sy
    msr ttbr0_el1, x1
    msr ttbr1_el1, xzr
    ldr x1, =0x0000000200993519 // IPS=40, EPD1, T0SZ=T1SZ=25, 4K, WB, IS.
    msr tcr_el1, x1
    mov x1, #0x04ff             // Attr0 Normal WB, Attr1 Device-nGnRE.
    msr mair_el1, x1
    tlbi vmalle1
    dsb sy
    isb
    ldr x1, =0x30d01805         // RES1 + I + C + M; alignment checks off.
    msr sctlr_el1, x1
    isb

    mov x0, x20
    ldr x1, =__kernel_image_start
    ldr x2, =__kernel_image_end
    sub x2, x2, x1
    mrs x3, cntfrq_el0
    ldr x4, =__root_image_start
    ldr x5, =__root_image_end
    sub x5, x5, x4
    lsr x6, x21, #2             // Actual firmware entry EL, for diagnostics.
    bl loader_main
.Lpark:
    wfe
    b .Lpark
.size _start, . - _start

// x0 = XNU entry, x1 = boot_args, x2 = end of modified physical memory.
.global enter_xnu
.type enter_xnu, %function
enter_xnu:
    msr daifset, #0xf
    mov x9, x0
    mov x10, x1
    // Clean copied code, data, page tables and boot metadata to PoC before
    // disabling our identity map. CTR_EL0 supplies the cache line size.
    mrs x3, ctr_el0
    ubfx x3, x3, #16, #4
    mov x4, #4
    lsl x4, x4, x3
    ldr x3, =_start
1:
    dc civac, x3
    add x3, x3, x4
    cmp x3, x2
    b.lo 1b
    dsb sy
    mrs x3, sctlr_el1
    bic x3, x3, #1
    bic x3, x3, #4
    bic x3, x3, #0x1000
    msr sctlr_el1, x3
    isb
    ic iallu
    tlbi vmalle1
    dsb sy
    isb
    mov x0, x10
    br x9
.size enter_xnu, . - enter_xnu

.global psci_version
.type psci_version, %function
psci_version:
    mov x0, #0
    movk x0, #0x8400, lsl #16
    smc #0
    ret
.size psci_version, . - psci_version

.section .bss.boot_tables, "aw", %nobits
.balign 4096
loader_l1:
    .skip 4096
