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

1. **Complete shell_cmds coverage.** The full directory/product inventory and
   first 15 standalone commands are in [shell-commands.md](shell-commands.md).
   Continue with the queued commands and their runtime/kernel requirements. Add commands in small dependency batches;
   prioritize file/directory operations, inspection, scripts and storage tools.
   Recompute exports from actual consumers and retain accounts/fenv as needed.
   Commands needing sockets or absent services must have explicit deferred status;
   do not reintroduce launchd or networking to satisfy their link dependencies.
   Acceptance: command-specific behavior tests, pipelines/redirections, job
   control and strict source/runtime audits. The inventory must account for the
   full source set even when particular commands remain blocked.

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
