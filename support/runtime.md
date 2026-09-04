# Standalone Darwin runtime

The first runtime is an ARM64/Cortex-A72 ABI probe on the embedded HFS+ RAM
disk. It uses source-built Apple components, dyld's static bootstrap libc,
ordinary process dylibs, and a minimal libSystem initializer. Libc exports are
retained according to the probe and component dependency closure. A separate
[console profile](launchd.md) extends that runtime for Apple's historical
launchd and a source-built `/bin/sh`; neither profile is a general macOS runtime.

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

The console profile builds shell_cmds, Expat and Libinfo; zsh remains deferred.
Historical launchd has an explicit version exception in the source lock.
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
time, and 1,024 fork/exec/wait cycles with coverage on all four CPUs. It requires
the new ordinary-file marker too. Set `ABI_STAGE=dynamic` on `make ... gate` to
run this full regression as part of the build/boot sequence. There is no dyld
shared-cache build step.
