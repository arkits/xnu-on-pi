# Script-driven console initialization

`userspace/init.c` is PID 1, staged at `/sbin/launchd` for XNU's existing initial
process pathname. It runs `/bin/sh /etc/rc start` and then supervises
`/bin/sh /etc/rc console`. The console branch execs `/bin/zsh -l`, retaining a
single direct child of PID 1. `/etc/rc` owns startup commands and environment.
The `--prepare-root` helper only remounts the embedded HFS root on `/dev/md0`.
It does not provide persistent-disk recovery or fsck.

PID 1 reaps all adopted children. Each supervised child creates a session,
acquires `/dev/console`, restores its initial termios state and becomes the
foreground process group. Fast exits, signals and failed execs are throttled
to at most one launch every two seconds. Startup has a 30-second bound; failure
starts a recovery shell, and exiting that shell retries `/etc/rc start`.

`/sbin/launchd --reboot` and `--halt` submit a root-owned request file under
`/var/run`. XNU forbids user signals to PID 1, so no signal-policy kernel change
is required. PID 1 runs `/etc/rc stop` with a five-second bound, sends TERM/CONT
to remaining processes, escalates to KILL after two seconds, reaps, syncs and
calls reboot. PID 1 also stops spawning on kernel-origin SIGTERM and never
exits on an error. A failed reboot leaves it quiescent.

Build with the prepared source archives and tools described in `runtime.md`:

```sh
make -f support/console.mk all
make -f support/console.mk gate SWIFTC=/path/to/swiftc
```

`userland` relinks the console runtime and stages the root; `root` additionally
creates `build/root/console.hfs`. The loader accepts that path via ROOT_IMAGE.
The gate can also use an existing image:

```sh
python3 support/console-test.py --image loader/build/loader.img
```

The `--session` gate also checks ZLE, completion, Vim, less, terminal resizing
and file/text workflows; see [session.md](session.md). Recovery still uses sh.

The gate checks console stdio, foreground terminal, file-backed accounts, fenv,
command substitution, orphan adoption/reaping, Ctrl-Z/bg/fg/Ctrl-C, three shell
crashes with respawn throttling, and orderly reboot. `--failed-startup` expects
an image whose `/etc/rc` exits unsuccessfully; it repairs the file through the
recovery shell and runs the same suite. Source-built ordinary dylib closure and
instruction audits remain mandatory. The separate ABI gate remains unchanged.

Libinfo's account file backend and Libsystem fenv remain. Historical launchd,
launchctl, liblaunch/bootstrap, Expat and plist staging are absent from the
active build and image. Their repositories remain for source history.

This is an unrestricted bring-up console without authentication, XPC, a service
registry, or the full shell_cmds utility set. AF_UNIX support is deferred.
Progress and validation evidence: `_archive/xnu-script-init.md`.

Both board configurations omit NETWORK_BASE: NETWORKING, SOCKETS and INET
are zero. The console gate's `--no-sockets` option checks raw AF_UNIX, IPv4,
IPv6 and socketpair calls return ENOSYS. This keeps the test from adding socket
exports to the runtime. Standalone libplatform sends simple diagnostics to
stderr instead of ASL/logd's socket transport. General digests and HMAC-DRBG
remain; TCP Fast Open AES and flow-divert HMAC adapters are removed.

On Pi 5, run `/usr/libexec/console-probe` and
`/usr/libexec/console-probe --no-sockets` at the `darwin#` prompt. Run
`/usr/libexec/console-probe --wait`, press Ctrl-Z, then use `bg` and `fg`.
After `JOB foreground resumed`, press Ctrl-C. `echo $?` should print 130.
`kill -KILL $$` should produce a new shell, throttled to at most one launch
every two seconds. `/sbin/launchd --reboot` should print `rc: shutdown` and
`init: shutdown synced` before rebooting. The separate ABI image should still
print the 2048-cycle SMP PASS marker.

Validation on 2026-09-04: both board kernels build with networking/sockets off.
The QEMU console and failed-startup recovery gates pass, including an idle
prompt Ctrl-C preserving the shell PID. The ABI gate passes all eight stages
and 2048 fork/exec cycles, with exactly 256 before-fork/after-exec observations
per CPU in the bound phase. Runtime closure/instruction audits, digest/PRNG
tests and loader image checks pass. Logs and image hashes are recorded in
`build/script-init-manifest.json` and the journal. The user tested the console
image on Pi 5 and reported that everything seems okay. This is console hardware
confirmation; the separate no-network ABI image also passed on Pi 5:

- Console: `loader/build/bcm2712/script-init/sdcard.img`
- ABI: `loader/build/bcm2712/script-init-abi/sdcard.img`

The validated console image SHA256 is
`7f58745a116a1c7717ec8a396b547b2e8d8decc99847d29d02302b31eb2a457e`.
See [next steps](next-steps.md) for the remaining milestones.
