# shell_cmds coverage

The pinned source cohort is inventoried below by source directory. “Queued” means
not yet compiled/validated for this image, not a proven platform blocker.
The first batch uses unmodified upstream sources. All installed standalone
commands are selected in `support/shell-commands.json`; their objects participate
in runtime export selection and every executable is audited for closure and
ARMv8 instruction compatibility. Accounts/fenv providers remain available.

| Source directory | Current coverage / next dependency check |
| --- | --- |
| alias | Shell builtin; upstream external wrappers also require tr; wrappers deferred. |
| apply | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| basename | Installed standalone `/bin/basename`; behavior covered by guest command gate. |
| chroot | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| date | Queued: multi-source date/vary, timezone and clock-setting behavior. |
| dirname | Installed standalone `/bin/dirname`; behavior covered by guest command gate. |
| echo | Installed standalone `/bin/echo`; behavior covered by guest command gate. |
| env | Installed standalone; session workflow covered, broader edge cases remain. |
| expr | Queued: generated parser and regex dependency closure. |
| false | Installed standalone `/bin/false`; behavior covered by guest command gate. |
| find | Installed standalone; session workflow covered, broader edge cases remain. |
| getopt | Installed standalone; session workflow covered, broader edge cases remain. |
| hexdump | Queued: multi-source formatting; also installs od. |
| hostname | Queued: audit hostname syscalls with networking disabled; no socket restoration. |
| id | Deferred: Apple OpenDirectory backend; plan local account-only mode without service machinery. |
| jot | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| kill | Installed standalone `/bin/kill`; behavior covered by guest command gate. |
| killall | Queued: KERN_PROC enumeration and permissions behavior. |
| lastcomm | Deferred: process accounting records are not configured. |
| locate | Deferred: locate, locate.bigram, locate.code plus database/update script pipeline; persistent index policy needed. |
| lockf | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| logname | Queued: define expected getlogin behavior without login sessions. |
| mktemp | Installed standalone; session workflow covered, broader edge cases remain. |
| nice | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| nohup | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| path_helper | Queued: path configuration files and script output. |
| printenv | Installed standalone `/bin/printenv`; behavior covered by guest command gate. |
| printf | Installed standalone `/bin/printf`; behavior covered by guest command gate. |
| pwd | Installed standalone `/bin/pwd`; behavior covered by guest command gate. |
| realpath | Installed standalone; session workflow covered, broader edge cases remain. |
| renice | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| script | Deferred: pseudo-terminal/session recording path needs runtime and kernel checks. |
| seq | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| sh | Installed /bin/sh; history disabled (NO_HISTORY); upstream ash product name mapped to sh. |
| shlock | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| sleep | Installed standalone `/bin/sleep`; behavior covered by guest command gate. |
| stdbuf | Deferred: preload/helper-library behavior needs dyld/runtime assessment. |
| su | Deferred: PAM/security session and audit dependencies; no authentication service staged. |
| systime | Queued: Mach host CPU statistics and reporting behavior. |
| tee | Installed standalone `/bin/tee`; behavior covered by guest command gate. |
| test | Installed standalone `/bin/test`; behavior covered by guest command gate. |
| time | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| true | Installed standalone `/bin/true`; behavior covered by guest command gate. |
| uname | Installed standalone `/bin/uname`; behavior covered by guest command gate. |
| users | Deferred: C++ and utmpx session records; init does not create login records. |
| w | Deferred: session records and process/host lookup; uptime alias needs separate assessment. |
| what | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| whereis | Queued: compile, audit runtime exports and add command-specific behavior coverage. |
| which | Installed standalone `/bin/which`; behavior covered by guest command gate. |
| who | Deferred: utmpx/wtmpx session records; no login database writer. |
| xargs | Installed standalone; session workflow covered, broader edge cases remain. |
| yes | Installed standalone `/bin/yes`; behavior covered by guest command gate. |

Additional products and aliases: `[` is installed as a symlink to `test`.
`od`, `groups`, `whoami`, and `uptime` remain deferred with hexdump, id and w.
The upstream `ash` target is our existing `/bin/sh`. `locate.bigram` and
`locate.code` are covered by the locate row. Upstream test-only products
`killall_test_prog` and `su_test_setauid` are not image commands.

The upstream alias wrapper list includes bg, cd, command, fc, fg, getopts, hash,
jobs, read, type, ulimit, umask, unalias and wait. These are shell facilities;
external wrappers are not staged. `fc`/history is available in zsh; sh still disables history. The alias row
also covers the generic wrapper itself. Tests, xcconfigs, xcodescripts and the
Xcode project are build/test metadata, not omitted command implementations.

The first guest batch tests all 15 standalone commands by absolute pathname,
including commands also supplied as shell builtins. Coverage includes arguments,
exit status, environment propagation, pathname handling, tee write/append,
pipelines, sleep validation and signal delivery to a child. Run:

```sh
/bin/sh /usr/libexec/shell-commands-test.sh
```

The console gate runs it before the existing random API and shutdown checks.
The zsh milestone adds env, mktemp, realpath, getopt, find and xargs.
Remaining batches include numeric and formatting tools. Service-dependent commands need explicit local behavior
or deferred status; do not restore launchd, OpenDirectory or sockets to link them.
File utilities such as cp, mv, rm and mkdir belong to other source packages;
they are outside this shell_cmds cohort. The [session](session.md) stages selected
file_cmds/text_cmds utilities and stty for 41 standalone commands in total.

Validation: the first batch passes the QEMU console gate, including all command
checks and the existing job-control, orphan, respawn, no-sockets, random API and
shutdown checks. Runtime closure covers 29 ARM64 files with 415 selected exports;
instruction audits pass. The user confirmed the guest command suite passes on
Pi 5 on 2026-09-04: `COMMANDS PASS: 15 standalone utilities, arguments, status,
files and pipelines`. Tested image:
`loader/build/bcm2712/shell-commands/sdcard.img`.
Artifact hash and logs are recorded in `build/shell-commands-manifest.json`.

First batch committed as `3ea920a`. The ordered remaining batches and their
acceptance checks are in [next-steps.md](next-steps.md).
