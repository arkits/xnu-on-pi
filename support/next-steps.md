# Next bring-up milestones

The baseline is script-driven PID 1 at `/sbin/launchd`, `/etc/rc` policy, and
networking/sockets disabled on both boards. The user confirmed the Pi 5 console
and ABI images pass on hardware. QEMU covers normal and failed startup, orphan cleanup, shell crash
throttling, job control, shutdown and all eight ABI stages with 2048 SMP cycles.
Preserve that baseline and its recovery image while implementing each milestone.

Hardware entropy and random APIs now also pass on Pi 5: the user reported
hardware reseed batches advancing from 3 to 4, all random API checks passing,
and all ABI stages plus 2048 SMP cycles passing. See [entropy.md](entropy.md).
Cold-boot/reboot repetition remains an unreported follow-up check. Preserve the
validated entropy images and the earlier script-init recovery images.

The [zsh session milestone](session.md) now implements zsh/ZLE/completion,
Vim, less and 41 standalone utilities on a 16 MiB RAM root. The user confirmed
both the session and ABI images pass on Pi 5. It includes the basic commands
from batches 2 and 3 below; their
broader edge-case matrix remains follow-up work. Persistent storage stays separate.

1. **Complete shell_cmds coverage in dependency batches.** The first 15
   standalone commands passed on Pi 5 and are committed as `3ea920a`.
   The full cohort is accounted for in [shell-commands.md](shell-commands.md).
   Execute the following sequence; an unbuilt command stays queued until its
   build and runtime requirements have been measured.

   - **Batch 2: script environment and paths.** Add env (including envopts),
     mktemp, realpath and getopt. Test env clearing/unsetting and exec failures;
     temporary files/directories, permissions and invalid templates; canonical
     paths, symlinks and missing paths; option parsing and error status. Exercise
     mktemp through the existing kernel-backed random implementation.
   - **Batch 3: traversal and subprocesses.** Add find and xargs. Audit FTS,
     regex, ACL/xattr and account lookups in find; inspect the Apple posix_spawnp
     branch and argument limits in xargs. Test nested trees, symlinks, pruning,
     spaces/newlines with NUL delimiters, exec batching, child failures and
     parallel execution. Use disposable RAM-root fixtures for deletion tests.
   - **Batch 4: formatting and numeric tools.** Add hexdump/od, expr, seq, jot
     and what. Handle generated parser and regex closure for expr, multi-source
     hexdump formatting, numeric limits, malformed input and binary data.
     Retain fenv support and audit any additional math exports.
   - **Batch 5: process and local system tools.** Evaluate apply, nice, nohup,
     renice, time, killall, lockf, shlock, chroot, hostname, date, systime,
     path_helper and whereis. Split these further when their dependencies differ.
     Check priority/permission behavior, process enumeration, lock contention,
     signals, paths and clock policy. systime uses Mach host statistics; it is
     not a clock-setting utility. Isolate date clock-setting tests from baseline
     time checks. Confirm hostname behavior with sockets still disabled.
   - **Batch 6: account/session and service-dependent work.** Design a local
     account-only id/groups/whoami path using retained Libinfo. Assess logname,
     users, who and w/uptime against init's lack of login records. Keep su/PAM,
     accounting-dependent lastcomm, locate's database pipeline, script's PTY
     path, stdbuf's preload behavior and shell history/wrappers explicitly
     deferred until their individual requirements and useful behavior are clear.

   For every batch, compile upstream sources first and document actual missing
   symbols before changing providers. Recompute runtime exports from all
   consumers; audit every installed executable and aliases. Add command-specific
   guest tests and run the console, no-sockets and random API gates, then request
   Pi 5 validation of a separately named image. Rerun the full ABI gate whenever
   shared runtime or kernel implementation changes. Record exact hashes, tests
   and hardware results before committing each accepted batch. Preserve accounts,
   fenv, Mach-message fixes and general digest/PRNG providers; do not restore
   launchd or networking to satisfy command dependencies.

   Track root-image space as binaries are added; measure usage before increasing
   the current 16 MiB RAM root. Keep install paths and aliases in the build
   manifest as the command set grows. Inventory cp/mv/rm/mkdir and other file
   utilities separately in their source package before the storage milestone.

2. **SD storage and persistent HFS+.** Identify the Pi 5 controller, pin/clock/
   power setup, firmware handoff and I/O Kit block-device integration. Bring up
   reads first, validate geometry/partition bounds, then writes and cache flushes
   using a disposable test card. Initially mount persistent HFS+ as a secondary
   volume with the validated RAM root still available for recovery. Add orderly
   flush/unmount and filesystem checking/recovery before selecting a writable
   persistent root. The current `--prepare-root` helper intentionally accepts
   only embedded md0; do not broaden it to blindly remount an SD filesystem.
   Acceptance: bounded/error-path I/O, sustained read/write verification,
   persistence across orderly reboot, interrupted-write recovery, and unchanged
   console/ABI gates. Root switching is a separate final checkpoint.

Keep `/sbin/launchd` pathname cleanup and AF_UNIX-only support as separate small
or independently validated changes. Continue recording findings and exact test
artifacts in `_archive`; record milestone outcomes in tracked support docs too.
