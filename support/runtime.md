# Standalone Darwin runtime

The first runtime is an ARM64/Cortex-A72 ABI probe on the embedded HFS+ RAM
disk. It uses source-built Apple components, dyld's static bootstrap libc,
ordinary process dylibs, and a minimal libSystem initializer. Libc exports are
retained according to the probe and component dependency closure. A separate
[console profile](console.md) extends that runtime for script-driven init
and a source-built `/bin/sh`; neither profile is a general macOS runtime.

## Release lock

`apple-sources.json` selects macOS 26.4 because the current kernel is based on
`xnu-12377.101.15`. Its tags come from Apple's immutable
[matching release manifest](https://github.com/apple-oss-distributions/distribution-macOS/blob/9c3c91eadd7417bc51c2d6c7bdaf8ce7dd902101/release.json).
`apple-release.json` preserves that manifest verbatim with its checksum in the
lock. Apple's `main` manifest currently describes macOS 26.0, including
`dyld-1323.3` and `xnu-12377.1.9`; those are not this kernel's release cohort.

```sh
python3 support/apple-sources.py
python3 support/apple-sources.py --json
```

The check verifies manifest identity, selected tags, tag commit IDs, source
repository presence, and ancestry. Local port commits and working changes are
allowed and reported. A checkout selecting another release tag fails, including
when the locked tag is an ancestor of a newer release. The parent repository's
gitlinks remain the record of local port commits. No check fetches or changes
source repositories. These local commits must be published before a remote
clone can reproduce them from the parent gitlinks.

The console profile builds shell_cmds, Libinfo and the [zsh session](session.md)
components. Expat and launch services remain excluded.
Historical launchd is retired from the active source lock.
Userspace dispatch is
not linked; the kernel's existing firehose archive uses libdispatch separately.
BearSSL and CoreOSMakefiles have explicit roles outside Apple's runtime release
list.

## Build and boot

Use the prepared kernel/header/toolchain environment documented in the archived
bring-up journals: Xcode tools, the unmodified CLT macOS 26.5 SDK, the 26.5 KDK,
AvailabilityVersions host prerequisites, and QEMU's raspi4b model. This is not a
clean-machine SDK installation script. The SDK supplies build headers/tools;
none of its binary libraries are copied into the guest.

```sh
make -f support/runtime.mk all
make -f support/runtime.mk gate \
  SWIFTC=/Users/tansanrao/Library/Developer/Toolchains/swift-DEVELOPMENT-SNAPSHOT-2026-08-30-a.xctoolchain/usr/bin/swiftc
```

`all` exports XNU headers and builds libsystem_kernel (including MIG generation),
libplatform, pthread, malloc, and Libc, followed by libdyld/dyld and libSystem.
Both process and dyld bootstrap variants are built. The recursive make sequence
preserves this order even with `-j`. The dyld archives are prerequisites of its
standalone link; process component link cycles use temporary interfaces derived
from real source definitions. The final links require complete symbol closure.

`all` finishes with Mach-O file-closure and instruction audits. `root` also
creates a fresh 8-MiB HFS+ image. `gate` also embeds that image with the existing
kernel in the loader and boots QEMU. Use `support/kernel.mk` separately if kernel
sources changed. Xcode's host caches and hdiutil's disk-image services require
normal host access when running under a restricted sandbox.

The file audit checks the probe's `/usr/lib/dyld` load command, the self-contained
MH_DYLINKER, absolute dylib install/dependency paths, and every transitive file.
It rejects missing files, symlinks, arm64e images, shared-cache-marked binaries,
staged caches/TBDs, dynamic-lookup imports, and extra dylibs. The link and audit
records are `build/runtime-link/sources.json`, `build/runtime-link/exports.json`,
and `build/runtime-audit.json` (which includes artifact SHA-256 values).

The guest checks that dyld reports no cache address/UUID, enumerates exactly the
probe plus eight expected dylibs, opens every image as an ordinary file, and
checks its Mach-O header against the loaded image. It also opens and checks
`/usr/lib/dyld`. The harness requires root selection on md0, static PID 1,
`ABI dyld files PASS: cache=none images=9`, and dynamic hello, in that order.

For the full ABI/SMP regression and negative build checks after building:

```sh
python3 support/runtime-checks-test.py
python3 support/abi-test.py --stage dynamic --log build/runtime-abi-regression.log
```

The dynamic regression retains malloc/TLS, pthreads, signals, pipes, commpage
time, and 2,048 fork/exec/wait cycles. The first 1,024 are unbound scheduling
stress; their CPU distribution is reported without assuming scheduler fairness.
The next 1,024 use XNU's DEVELOPMENT-only CPU binding sysctl: each CPU performs
256 forks and 256 post-exec observations, with each child moved to the next CPU
before exec and rebound after exec replaces its thread. Dyld/libSystem startup
placement remains unbound; the test does not claim to pin those initializers.
The loader must be built with `ABI_TEST=1` to supply `enable_skstb=1`;
the `gate` target sets this automatically. Missing binding support fails the test.
It requires
the new ordinary-file marker too. Set `ABI_STAGE=dynamic` on `make ... gate` to
run this full regression as part of the build/boot sequence. There is no dyld
shared-cache build step.

## Pi 5 hardware ABI image

After building the BCM2712 kernel and running `make -f support/runtime.mk root`:

```sh
make -C loader BOARD=bcm2712 DIAGNOSTIC=0 ABI_TEST=1 \
  BUILD_DIR=build/bcm2712/abi-fixes ROOT_IMAGE=../build/root/dynamic.hfs \
  DTB=build/firmware/bcm2712-rpi-5-b.dtb sdcard
```

Supply the Embedded Swift `SWIFTC` override above if needed. Flash
`loader/build/bcm2712/abi-fixes/sdcard.img` and capture UART from power-on.
The final success marker is
`ABI SMP fork/exec PASS: mask=0xf cycles=2048 unbound=1024 bound=1024`.
PID 1 then sleeps indefinitely. There is no shell prompt. `abi-test.py` itself
drives Pi 4 QEMU, not a physical serial port.

The Pi 5 hardware run passed all eight stages and all 2,048 cycles on
2026-09-04. Unbound before-fork/after-exec counts were 267/268, 247/249,
257/255 and 253/252 for CPUs 0–3; the bound phase reported 256/256 on every
CPU. The tested SD image SHA-256 is
`5c2cef3c70e75619855c1562d99b1b4f9a8df819d3c5fdc3054beb5398634fca`.
The separate deliberate-panic/reset and console/respawn regressions passed
under Pi 4 QEMU. The hardware ABI pass does not exercise deliberate panic/reset.
