// Stage 1 has no dyld, libc, TLS or startup runtime dependency.
.text
.p2align 2
.globl _start
_start:
    adrp x0, console@PAGE
    add x0, x0, console@PAGEOFF
    mov x1, #2
    mov x2, #0
    mov x16, #5 // open
    svc #0x80
    b.cs fail
    mov x19, x0
    mov x16, #20 // getpid
    svc #0x80
    b.cs fail
    cmp x0, #1
    b.ne fail
    mov x0, x19
    adrp x1, Lpassed@PAGE
    add x1, x1, Lpassed@PAGEOFF
    mov x2, #(Lpassed_end-Lpassed)
    mov x16, #4 // write
    svc #0x80
    b.cs fail
    cmp x0, #(Lpassed_end-Lpassed)
    b.ne fail
#if PROBE_DYNAMIC
    // Preserve console diagnostics during dyld and libSystem initialization.
    mov x20, #0
2:
    mov x0, x19
    mov x1, x20
    mov x16, #90 // dup2
    svc #0x80
    b.cs fail
    add x20, x20, #1
    cmp x20, #3
    b.ne 2b
    // Continue the ordered gate through the real executable loader and dyld.
    adrp x0, dynamic_probe@PAGE
    add x0, x0, dynamic_probe@PAGEOFF
    sub sp, sp, #32
    stp x0, xzr, [sp]
    str xzr, [sp, #16]
    mov x1, sp
    add x2, sp, #16
    mov x16, #59 // execve
    svc #0x80
    // Successful exec never returns.
    mov x0, x19
    adrp x1, Lexec_failed@PAGE
    add x1, x1, Lexec_failed@PAGEOFF
    mov x2, #(Lexec_failed_end-Lexec_failed)
    mov x16, #4
    svc #0x80
    b fail
#endif
    // PID 1 must remain alive; sleep through select with no descriptors.
1:
    sub sp, sp, #16
    mov x8, #1
    str x8, [sp]
    str xzr, [sp, #8]
    mov x0, #0
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, sp
    mov x16, #93 // select
    svc #0x80
    add sp, sp, #16
    b 1b
fail:
    // A stage-1 failure is intentionally visible as an init-exit panic.
    mov x0, #101
    mov x16, #1
    svc #0x80
    b fail
.section __TEXT,__cstring
console: .asciz "/dev/console"
Lpassed: .ascii "ABI stage 1 PASS: static ARM64 raw syscalls, PID 1, console\n"
Lpassed_end:
    .byte 0
#if PROBE_DYNAMIC
dynamic_probe: .asciz "/usr/libexec/abi-probe"
Lexec_failed: .ascii "ABI FAIL: static launcher execve returned\n"
Lexec_failed_end:
    .byte 0
#endif
