# Apple launchd and the console shell

The `launchd` submodule's `xnu-on-pi` branch starts at Apple's
`launchd-258.25`. This pre-XPC version includes the Mach bootstrap server,
kqueue event loop, job import, process spawning and supervision. The newer
842 source depends on private XPC interfaces. Launchd is an explicit historical
exception in `apple-sources.json`; the process runtime, shell_cmds, Expat and
Libinfo remain in the macOS 26.4 release cohort.

`userspace/LaunchDaemons/org.xnu-on-pi.console.plist` runs `/bin/sh -i` with
`StandardInPath`, `StandardOutPath` and `StandardErrorPath` set to
`/dev/console`. The port adds StandardInPath to 258, requires configured
stdio opens to succeed, and establishes the terminal after `setsid`.
RunAtLoad starts the shell; KeepAlive restarts it after exit.

The standalone launchctl frontend uses Expat and Apple's liblaunch protocol.
It supports `bootstrap`, `load path`, `check path`, and `list`. Bootstrap
remounts the fresh HFS root on `/dev/md0` writable, then reads
`/System/Library/LaunchDaemons`. It does not provide fsck or persistent-disk
recovery. XML dictionaries, arrays, strings, integers and booleans are supported. Binary plists and date/data/real values are not.
Apple's original CoreFoundation launchctl source remains in the submodule.
The frontend does not implement all launchctl commands or a login service.

## Build

Use the prepared tools and source archives described in `runtime.md` and the
archived journals. From the repository root:

```sh
make -f support/launchd.mk all
make -f support/launchd.mk gate \
  SWIFTC=/Users/tansanrao/Library/Developer/Toolchains/swift-DEVELOPMENT-SNAPSHOT-2026-08-30-a.xctoolchain/usr/bin/swiftc
```

`all` builds the kernel, the existing runtime archives, and the console
userland. `userland` is the incremental entry point once those prerequisites
exist. `root` also creates an 8-MiB HFS+ image. `gate` rebuilds the loader with
that image and runs an interactive QEMU test. The loader's ordinary `run`
target accepts `ROOT_IMAGE=../build/root/console.hfs` for manual use.

The separate outputs are `build/console-runtime-root`,
`build/root/console-tree`, and `build/root/console.hfs`. They preserve the ABI
probe's runtime root. The link uses ordinary ARM64 dylibs and strict symbol
closure; no host binary libraries or dyld shared cache are copied into the guest.
Audit records are `build/console-runtime-audit.json` and
`build/console-runtime-link/{sources,exports}.json`.

## Kernel and runtime dependencies

Launchd requires Unix sockets, including socketpair and descriptor passing.
The old minimal kernel omitted SOCKETS. This XNU release's socket code also
requires the INET layer and its usual Skywalk, policy, filtering and multipath
dependencies. BCM2711 now enables those source components. It has no physical
network-interface driver. IPsec and network kernel debugging remain disabled;
small guards remove their references from enabled networking code.

TCP Fast Open uses BearSSL's constant-time AES-128 CBC implementation, and
flow-divert authentication uses its HMAC-SHA1 implementation. This does not
provide XNU's full CRYPTO KPI. Libinfo reads root/wheel records through Apple's
file backend without Directory Services or a cache daemon. The three required
ARM64 fenv operations live in Libsystem. Its initializer refreshes the inherited
bootstrap port at startup and after fork. Standalone libsyscall uses normal
Mach message-queue options when dispatch is absent. The shell uses upstream
NO_HISTORY. Serial input starts once even though the early BSD console and
normal Mach startup both request it.

## Validation

```sh
python3 support/launchd-plist-test.py
make -f support/bearssl-tests.mk
python3 support/runtime-checks-test.py
```

The QEMU console gate checks PID-1 launchd, a supervised shell with parent 1,
all three descriptors referring to the foreground console, writable `/tmp`,
root account lookup, fenv state, Mach service registration/lookup, and shell fork/exec with command
substitution. It then exits the shell with status 23 and requires a different
shell PID plus the corresponding wait status in `launchctl list`.

The final console gate passed on 2026-09-04 with shell PID 3, exit status 23,
and replacement PID 7 (raw wait status 5888). The serial transcript is
`build/launchd-boot.log`. Plist fixtures, runtime/source-lock negative checks,
crypto comparisons, and the 14-image runtime/instruction audits passed.
The separate ABI regression passed 1024 fork/exec cycles across four CPUs
before the final serial-start and child bootstrap-cache fixes; the final
console gate exercises both fixes. Physical Raspberry Pi validation remains
outstanding.

This image provides an unrestricted root bring-up console. It does not include
authentication, syslogd, Directory Services, XPC, or a complete set of command
line utilities. Launchd writes its enabled diagnostics directly to the console.
See `_archive/xnu-bcm2711-launchd.md` for the work log and boot results.
