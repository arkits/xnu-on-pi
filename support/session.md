# Single-user zsh RAM-root session

The session combines source-built zsh 5.9, its line editor and completion system,
ncurses terminal capabilities, tiny Vim (`vim` and `vi`), less, and 41 standalone
commands. Startup and recovery continue to use `/bin/sh`; PID 1 retains session
setup, orphan reaping, respawn throttling and shutdown. Normal `/etc/rc console`
starts `/bin/zsh -l`. Networking and sockets remain disabled.

The source lock now includes release-matched zsh, ncurses, Vim, less, file_cmds,
text_cmds, adv_cmds and libutil. Selected portable OpenLibm v0.8.7 routines supply
math; sort uses the existing BearSSL source for SHA256. Host configure probes
are build tools only. Final executables are relinked with the source runtime;
closure and instruction audits cover the entire staged executable set.

`support/session-build.py` builds the configured components. The command manifest
selects ordinary utilities from their source packages. Run `make -f
support/console.mk userland` with the previously prepared kernel/runtime archives;
`root` packages a 16 MiB HFS+ RAM root. The loader overlap guard still protects
the existing kernel placement. Completion staging includes the general helper
functions and definitions for installed commands rather than every platform's
uninstalled software. The staging tree is approximately 8.7 MiB.

The console starts with `TERM=vt100` and defaults to 80 columns by 24 rows when
no dimensions are reported. Serial consoles do not automatically convey the
terminal emulator's window size. Set matching dimensions with:

```sh
stty rows 40 cols 120
```

Use `vi file` to edit, `less file` to page, and Tab/history keys in zsh. `.zshrc`
sets `EDITOR`, `VISUAL`, `PAGER`, completion and a history file. `.vimrc` supplies
basic editing defaults. Root startup normalizes ownership of the trusted system
paths before zsh runs so completion security checks remain enabled.

All files, history and configuration changes are volatile until SD-backed storage
is implemented. Keep files small enough for the RAM root. This is a C-locale
session; an installed Unicode locale and general iconv conversion remain future
work. Tiny Vim omits GUI, plugins requiring its full scripting feature set,
terminal jobs, networking, and diff support; it provides ordinary text editing.

The utility profile has explicit limits: cp copies data and ordinary attributes
without xattrs and rejects `-p`; mv rejects cross-filesystem moves; rm rejects
secure removal with `-P`; named chmod ACL entries require an unavailable
membership service. ls prints ACL UUIDs. grep supports plain files but omits
compressed-input options. No directory services or networking are restored.

Guest checks:

```sh
/bin/sh /usr/libexec/session-test.sh
/bin/sh /usr/libexec/shell-commands-test.sh
/usr/libexec/console-probe
/usr/libexec/console-probe --no-sockets
/usr/libexec/console-probe --signal-mask
/usr/libexec/random-probe --hardware
```

The host console gate with `--session` additionally exercises line editing,
history, completion, Vim and less alongside job control, orphan reaping, shell
crash throttling and shutdown. QEMU console, failed-startup recovery and ABI
gates pass; the ABI gate completes all eight stages and 2048 SMP cycles. Runtime
closure selects 719 exports and audits 59 ARM64 images. The user confirmed both
the Pi 5 session and matching ABI images pass on hardware. Exact hashes are in `build/zsh-session-manifest.json`; findings are
in `_archive/xnu-zsh-session.md`.

## Pi 5 hardware handoff

Flash `loader/build/bcm2712/zsh-session/sdcard.img` for the normal session.
The matching ABI regression is `loader/build/bcm2712/zsh-session-abi/sdcard.img`.
Both use the new board kernel with fdesc, serial window-size support and the
sigsuspend spurious-wakeup fix. The latter prevents SIGINT remaining blocked
after a stopped foreground job.

After running the guest checks above:

1. At `darwin#`, try Tab completion and Up/Down history. Type an unfinished
   command and press Ctrl-C; it must be discarded. Empty-prompt Ctrl-C must
   preserve a responsive shell.
2. Run `/usr/libexec/console-probe --wait`, press Ctrl-Z, then `bg` and `fg`.
   After `JOB foreground resumed`, press Ctrl-C; `echo $?` must report 130.
3. Run `vi /tmp/note`, insert text, Escape, `:wq`, then `cat /tmp/note`.
   Open a longer file in less; check paging, `/` search and `q`.
4. Set dimensions matching your terminal with `stty rows 40 cols 120`;
   `echo $LINES $COLUMNS` should report `40 120`.
5. Exit zsh and confirm init starts another session. Check history survives
   shell exit within this boot. Reboot with `/sbin/launchd --reboot`;
   expect `init: shutdown synced`. RAM-root changes do not survive reboot.

The separate ABI image must report all eight stages and
`ABI SMP fork/exec PASS: mask=0xf cycles=2048 unbound=1024 bound=1024`.

Accepted image SHA256 hashes:

- Session: `63aece1366cc93c77e5422aa512db0dcd7af604958bb2e2b57298201add270ca`
- ABI: `d9f197aabf6a49d21d1cc54a04f165bc93fcf5011156ba2003df0747e5365fbc`
