# Hardware entropy and random APIs

Pi 5 now requires an RNG200 boot seed. The loader initializes the SoC peripheral
at `0x107d208000`, collects 256 bytes within one second and passes them through
`/chosen/random-seed`. XNU derives its early/kernel/collector seeds through its
existing path and erases the device-tree seed. A missing, unhealthy or stalled
boot source stops boot; timer values and deterministic bytes are not substitutes.
An `entropy-source=rng200` property prevents the Pi 5 kernel from accepting an
old loader. This marker is compatibility checking, not loader authentication.

The register interface and device address come from the upstream
[Broadcom RNG200 driver](https://github.com/torvalds/linux/blob/master/drivers/char/hw_random/iproc-rng200.c)
and [BCM2712 device tree](https://android.googlesource.com/kernel/common/+/refs/heads/android-mainline/arch/arm64/boot/dts/broadcom/bcm2712.dtsi).
The small register/FIFO state machine is shared between loader and kernel.
It checks the hardware's lockout/NIST-failure flags and additionally rejects
zero, all-one and repeated adjacent 128-bit blocks. These checks catch gross
faults; they do not establish an entropy rate or cryptographic certification.
Seed values and hardware FIFO contents are never logged.

The Pi 5 platform maps RNG200 after startup, preserving latched health state.
Nonblocking reads assemble complete 64-byte batches, at most once per second.
The entropy callback hashes fresh hardware bytes together with healthy XNU
timing-collector output before feeding the registered BearSSL HMAC-DRBG.
The timing collector retains its own startup and health tests. Hardware failure
or a FIFO stalled across attempts for more than five seconds stops the kernel
rather than silently degrading to a different source. The read-only
`kern.bcm2712_entropy_batches` statistic reports delivered hardware batches.

Standalone libc's `arc4random`, `arc4random_buf` and `arc4random_uniform` now use
`getentropy`, backed by the same kernel PRNG as `/dev/random` and `/dev/urandom`.
They do not select the previous legacy RC4 fallback. Buffer requests are split
at the syscall's 256-byte limit, errors abort, and uniform bounds use rejection
sampling. There is no cached userspace random stream to duplicate across fork.
General BearSSL digest/PRNG providers and the existing Mach-message fixes remain.

QEMU does not implement this hardware source. Pi 4 QEMU loader builds must set
`TEST_ENTROPY=1`; that produces a conspicuous deterministic-test-seed warning.
Pi 5 builds reject the option. The console/runtime makefile gates set it for
QEMU. Physical Pi 4 boot uses RNG200 at its own SoC address, but ongoing hardware
reseed integration in this milestone is Pi 5 only.

Build/test with prepared kernel/runtime prerequisites:

```sh
make -f support/entropy-tests.mk
make -f support/bearssl-tests.mk
make -f support/runtime.mk libc-full
make -f support/console.mk root
```

The existing console gate now also runs `/usr/libexec/random-probe`. It covers
getentropy bounds/errors, both random devices, scalar/buffer/uniform APIs,
large buffers, fork separation and concurrent threads. Output differences are
functional regression checks, not proof of entropy quality. Register mocks run
the production loader and runtime code through timeout, partial data, lock
contention, rate limits, health failures and rejected-buffer erasure.

For Pi 5 hardware testing, flash the new console image and look for:

```text
ENTROPY seed PASS: RNG200, 256 bytes; values withheld
BCM2712 entropy: RNG200 runtime source ready
```

At the console run:

```sh
/usr/libexec/random-probe --hardware
/usr/libexec/console-probe
/usr/libexec/console-probe --no-sockets
```

Require both `RANDOM hardware reseed PASS` (batch count advances) and
`RANDOM APIs PASS`. Repeat on a cold boot and after `/sbin/launchd --reboot`.
Retain the previous script-init image as a recovery baseline. If seed acquisition
fails, capture the diagnostic; do not enable a deterministic workaround on Pi 5.
The separately rebuilt ABI image should pass all stages and 2048 SMP cycles.
On 2026-09-04 the user confirmed both images pass on Pi 5. The console log
reports `RANDOM hardware reseed PASS: batches=3 -> 4` and `RANDOM APIs PASS`.
The ABI log passes stages 1–8 and all 2048 SMP cycles, including 256 bound cycles
per CPU. Cold-boot/reboot repetition and the additional console probes were not
separately reported in this result.

Local validation completed on 2026-09-04: both board kernels, host entropy fault
and timeout tests, loader fixtures, digest/PRNG checks, runtime audits, QEMU
console/random API gate and all ABI stages with 2048 SMP cycles pass. Artifact
hashes and log references are in `build/hardware-entropy-manifest.json`.
The console image is `loader/build/bcm2712/hardware-entropy/sdcard.img`; the ABI
image is `loader/build/bcm2712/hardware-entropy-abi/sdcard.img`.
