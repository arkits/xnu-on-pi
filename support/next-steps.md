# Next bring-up milestones

The baseline is script-driven PID 1 at `/sbin/launchd`, `/etc/rc` policy, and
networking/sockets disabled on both boards. The user confirmed the Pi 5 console
image works. QEMU covers normal and failed startup, orphan cleanup, shell crash
throttling, job control, shutdown and all eight ABI stages with 2048 SMP cycles.
Preserve that baseline and its recovery image while implementing each milestone.

1. **Finish hardware regression coverage.** Flash the existing
   `loader/build/bcm2712/script-init-abi/sdcard.img` and capture the final
   `ABI SMP fork/exec PASS: mask=0xf cycles=2048 unbound=1024 bound=1024` marker.
   The previously validated ABI image predates networking removal; do not count
   that result as validation of this image. No rebuild is needed for this check.

2. **Hardware entropy and random APIs.** Start by tracing the deterministic
   256-byte seed in `loader/Loader.swift`, XNU's entropy collection/reseed path,
   and `xnu/osfmk/prng/bearssl_prng.c`. Verify the Pi 5 entropy source and its
   initialization, readiness and failure behavior against hardware documentation
   before implementation. Feed the established kernel entropy/PRNG path rather
   than creating a separate BearSSL generator for each consumer. Audit remaining
   deterministic fallbacks and user random APIs. Keep QEMU test entropy explicit.
   Acceptance: hardware readiness/failure tests, seed/reseed integration, user
   random API coverage and the existing digest/PRNG, console and ABI gates.
   Differing output across boots alone does not establish entropy quality.

3. **Complete shell_cmds coverage.** Inventory every command in the pinned
   source cohort and record whether it builds, is shell-builtin-only, or needs
   missing runtime/kernel facilities. Add commands in small dependency batches;
   prioritize file/directory operations, inspection, scripts and storage tools.
   Recompute exports from actual consumers and retain accounts/fenv as needed.
   Commands needing sockets or absent services must have explicit deferred status;
   do not reintroduce launchd or networking to satisfy their link dependencies.
   Acceptance: command-specific behavior tests, pipelines/redirections, job
   control and strict source/runtime audits. The inventory must account for the
   full source set even when particular commands remain blocked.

4. **SD storage and persistent HFS+.** Identify the Pi 5 controller, pin/clock/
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
