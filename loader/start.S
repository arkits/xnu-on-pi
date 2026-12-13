.section .text.boot, "ax"
.global _start
.type _start, %function
_start:
    msr daifset, #0xf
    mrs x3, mpidr_el1
#if BCM2712
    // A76 core number is Aff1. Firmware holds secondary CPUs in PSCI.
    ubfx x3, x3, #8, #8
    cbnz x3, .Lpark
#else
    and x3, x3, #0xff
    cbnz x3, .Lpi4_secondary
#endif
#if !BCM2712
    // A real Pi 4's firmware stub holds CPUs 1-3 itself, at EL2, polling the
    // spin table (0xd8 + 8 * core). XNU's reset vector runs only at EL1, so
    // move them into .Lpi4_secondary first: it clears its slot on arrival
    // (the sign it is there) and later takes XNU's release through .Lto_el1.
    // (QEMU starts every core here already; a core in .Lpi4_secondary sent to
    // _start comes straight back to it.) MMU and caches are off on all sides.
    mov x22, #1                  // CPU 0 plus each acknowledged secondary
    adr x5, _start
    mov x6, #1
5:
    mov x7, #0xd8
    add x7, x7, x6, lsl #3
    str x5, [x7]
    dsb sy
    sev
    movz x8, #0x40, lsl #16      // ~4M polls: a core that never comes is left
6:
    ldr x9, [x7]
    cbz x9, .Lpi4_ack
    subs x8, x8, #1
    b.ne 6b
    str xzr, [x7]
    dsb sy
    b 7f
.Lpi4_ack:
    mov x9, #1
    lsl x9, x9, x6
    orr x22, x22, x9
7:
    add x6, x6, #1
    cmp x6, #4
    b.lo 5b
#endif
    mov x20, x0                  // Firmware FDT, preserved across EL transition.
    mrs x21, CurrentEL
    adr x9, .Lprimary_el1
    b .Lto_el1

#if !BCM2712
.Lpi4_secondary:
    mov x4, #0xd8
    add x4, x4, x3, lsl #3
    str xzr, [x4]                // here: the primary waits for this
    dsb sy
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
    br x9
1:
    mov x11, #(1 << 31)          // HCR_EL2.RW; no virtualization or SMC trap.
    msr hcr_el2, x11
#if !BCM2712
    // Present the same CPU identity to the EL1 reset vector as to the stub.
    mrs x11, midr_el1
    msr vpidr_el2, x11
    mrs x11, mpidr_el1
    msr vmpidr_el2, x11
#endif
    mov x11, #3
    msr cnthctl_el2, x11
    msr cntvoff_el2, xzr
    msr cptr_el2, xzr
    // MDCR_EL2 resets UNKNOWN: give EL1 every PMU counter (HPMN = PMCR_EL0.N) and trap no debug/PMU access.
    mrs x11, pmcr_el0
    ubfx x11, x11, #11, #5
    msr mdcr_el2, x11
    ldr x11, =0x30d00800         // SCTLR_EL1 RES1 bits, MMU/caches off.
    msr sctlr_el1, x11
    mov x11, #0x3c5
    msr spsr_el2, x11
    msr elr_el2, x9
    isb
    eret

.Lprimary_el1:
    // Catch the loader's own exceptions: report and blink, never hang silently.
    adr x1, loader_vectors
    msr vbar_el1, x1
    isb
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
#if BCM2712
    mov x7, #0                   // PSCI, no spin table
#else
    mov x7, x22
#endif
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
.global panic_buffer_address
.type panic_buffer_address, %function
panic_buffer_address:
    ldr x0, =__panic_buffer_start
    ret
.size panic_buffer_address, . - panic_buffer_address

.type psci_version, %function
psci_version:
    mov x0, #0
    movk x0, #0x8400, lsl #16
    smc #0
    ret
.size psci_version, . - psci_version

// Each entry passes ESR, ELR, FAR and its own index to loader_exception
// on a fresh stack.
.macro loader_vector index
    .balign 128
    mrs x0, esr_el1
    mrs x1, elr_el1
    mrs x2, far_el1
    mov x3, #\index
    ldr x4, =__stack_top
    mov sp, x4
    b loader_exception
.endm

.text
.balign 2048
loader_vectors:
    loader_vector 0
    loader_vector 1
    loader_vector 2
    loader_vector 3
    loader_vector 4
    loader_vector 5
    loader_vector 6
    loader_vector 7
    loader_vector 8
    loader_vector 9
    loader_vector 10
    loader_vector 11
    loader_vector 12
    loader_vector 13
    loader_vector 14
    loader_vector 15
.ltorg

.section .bss.boot_tables, "aw", %nobits
.balign 4096
loader_l1:
    .skip 4096
