#!/usr/bin/env python3
"""Exercise script init, console sessions, orphan reaping and bounded respawn."""
import argparse
from pathlib import Path
import re
import selectors
import shlex
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--image', type=Path, default=ROOT / 'loader/build/loader.img')
parser.add_argument('--log', type=Path, default=ROOT / 'build/console-boot.log')
parser.add_argument('--timeout', type=float, default=600)
parser.add_argument('--failed-startup', action='store_true', help='image has an rc that exits unsuccessfully; repair it from recovery')
parser.add_argument('--session', action='store_true', help='exercise zsh editing, completion, editor and pager')
parser.add_argument('--no-sockets', action='store_true', help='require disabled AF_UNIX/INET/INET6 syscalls')
args = parser.parse_args()
command = ['qemu-system-aarch64', '-M', 'raspi4b', '-kernel', str(args.image),
           '-dtb', str(ROOT / 'loader/firmware/bcm2711-rpi-4-b.dtb'), '-display', 'none',
           '-serial', 'stdio', '-monitor', 'none', '-no-reboot']
process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, bufsize=0)
selector = selectors.DefaultSelector()
selector.register(process.stdout, selectors.EVENT_READ)
transcript = bytearray()
start = time.monotonic()
log = args.log.open('wb')

def send(command, newline=True):
    process.stdin.write(command.encode() + (b'\n' if newline else b''))
    process.stdin.flush()

def expect(pattern, offset=0):
    while time.monotonic() - start < args.timeout:
        output = bytes(transcript).replace(b'\r', b'')
        if re.search(rb'(?:^|\n)CANCEL_BAD\n', output):
            raise RuntimeError('Ctrl-C failed to discard the edited command')
        if b'panic(cpu' in output or b'CONSOLE FAIL:' in output or b'RANDOM FAIL:' in output or b'COMMANDS FAIL:' in output or b'SESSION FAIL:' in output or b'EXC_GUARD AST' in output:
            raise RuntimeError('guest failure')
        match = re.search(pattern, output[offset:])
        if match:
            return match, offset + match.end()
        if process.poll() is not None:
            raise RuntimeError(f'QEMU exited {process.returncode} before {pattern!r}')
        for key, _ in selector.select(0.25):
            data = key.fileobj.read(16384)
            if data:
                log.write(data); log.flush(); transcript.extend(data)
                print(data.decode(errors='replace'), end='', flush=True)
    raise TimeoutError(f'waiting for {pattern!r}; see {args.log}')

try:
    _, pos = expect(rb'init: PID 1 ready')
    if args.failed_startup:
        _, pos = expect(rb'init: startup FAILED; recovery shell', pos)
        _, pos = expect(rb'darwin# ', pos)
        lines = (ROOT / 'userspace/rc').read_text().splitlines()
        send('/sbin/launchd --prepare-root; printf \'%s\\n\' ' + ' '.join(map(shlex.quote, lines)) + ' > /etc/rc; exit')
    _, pos = expect(rb'init: startup PASS', pos)
    _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
    send('/usr/libexec/console-probe --signal-mask')
    _, pos = expect(rb'CONSOLE sigsuspend mask PASS', pos)
    send("printf 'SHELL_%s pid=%s ppid=%s\\n' ready \"$$\" \"$PPID\"; /usr/libexec/console-probe; /usr/libexec/console-probe --orphan")
    match, pos = expect(rb'SHELL_ready pid=(\d+) ppid=1\n', pos)
    first_pid = int(match[1])
    _, pos = expect(rb'CONSOLE probe PASS', pos)
    match, pos = expect(rb'ORPHAN adopted pid=(\d+) ppid=1\n', pos)
    orphan = int(match[1])
    send(f"/usr/libexec/console-probe --gone {orphan}")
    _, pos = expect(rb'ORPHAN reaped PASS', pos)
    send('/usr/libexec/console-probe --wait')
    _, pos = expect(rb'JOB ready pid=\d+\n', pos)
    send('\x1a', False)
    _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
    send('jobs; bg; jobs')
    _, pos = expect(rb'[Rr]unning', pos)
    _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
    send('fg')
    # fg prints the command before tcsetpgrp; wait for the job to verify ownership.
    _, pos = expect(rb'JOB foreground resumed', pos)
    send('\x03', False)
    _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
    send("printf 'INT_%s status=%s\\n' done \"$?\"")
    _, pos = expect(rb'INT_done status=130\n', pos)
    _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
    # Synchronize on an edited line, then verify Ctrl-C discards it.
    send("printf 'CANCEL_BAD\\n'", False)
    _, pos = expect(rb'CANCEL_BAD', pos)
    time.sleep(0.2)
    send('\x03', False)
    _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
    # Ctrl-C at an empty prompt must redraw and preserve the shell PID.
    time.sleep(0.2)
    send('\x03', False)
    _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
    send("printf 'PROMPT_%s pid=%s\\n' survived \"$$\"")
    match, pos = expect(rb'PROMPT_survived pid=(\d+)\n', pos)
    if int(match[1]) != first_pid:
        raise RuntimeError('Ctrl-C at the prompt terminated the shell')
    for attempt in range(3):
        send('kill -KILL $$')
        _, pos = expect(rb'init: console pid=\d+ status=9\n', pos)
        exited = time.monotonic()
        _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
        if attempt and time.monotonic() - exited < 1.5:
            raise RuntimeError('fast crash respawn was not throttled')
    send("printf 'RESPAWN_%s pid=%s ppid=%s\\n' ready \"$$\" \"$PPID\"; /usr/libexec/console-probe")
    match, pos = expect(rb'RESPAWN_ready pid=(\d+) ppid=1\n', pos)
    if int(match[1]) == first_pid:
        raise RuntimeError('shell PID did not change')
    _, pos = expect(rb'CONSOLE probe PASS', pos)
    if args.no_sockets:
        send('/usr/libexec/console-probe --no-sockets')
        _, pos = expect(rb'SOCKETS disabled PASS', pos)
    if args.session:
        send('stty rows 30 cols 100')
        _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
        send("printf 'SIZE_%s_%s\\n' $LINES $COLUMNS")
        _, pos = expect(rb'SIZE_30_100', pos)
        send('stty rows 24 cols 80')
        _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
        send('/bin/sh /usr/libexec/session-test.sh')
        _, pos = expect(rb'SESSION workflow PASS:', pos)
        send("printf 'COMPSYS_%s\\n' $+functions[compdef]")
        _, pos = expect(rb'COMPSYS_1', pos)
        send("printf 'ZLE_%s\\n' okx\x7f")
        _, pos = expect(rb'ZLE_ok\n', pos)
        send("printf 'HISTORY_%s\\n' ready")
        _, pos = expect(rb'HISTORY_ready\n', pos)
        send('\x1b[A')
        _, pos = expect(rb'HISTORY_ready\n', pos)
        send('touch /tmp/completion-proof')
        _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
        send("printf 'COMPLETION_%s\\n' /tmp/completion-pr\t")
        _, pos = expect(rb'COMPLETION_/tmp/completion-proof\n', pos)
        send('vi /tmp/editor-proof')
        _, pos = expect(rb'New', pos)
        send('iEDITOR_SAVED\x1b:wq', True)
        _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
        send("printf 'EDITOR_%s\\n' $(cat /tmp/editor-proof)")
        _, pos = expect(rb'EDITOR_EDITOR_SAVED\n', pos)
        send("printf 'line %s\\n' {1..60} > /tmp/pager-proof; less /tmp/pager-proof")
        _, pos = expect(rb'line 1', pos)
        send('/line 50')
        _, pos = expect(rb'line 50', pos)
        send('q', False)
        _, pos = expect(rb'darwin# .*?\x1b\[\?2004h', pos)
        send("printf 'INTERACTIVE_%s\\n' PASS")
        _, pos = expect(rb'INTERACTIVE_PASS\n', pos)
    send('/bin/sh /usr/libexec/shell-commands-test.sh')
    _, pos = expect(rb'COMMANDS PASS:', pos)
    send('/usr/libexec/random-probe')
    _, pos = expect(rb'RANDOM APIs PASS', pos)
    send('/sbin/launchd --reboot')
    _, pos = expect(rb'rc: shutdown', pos)
    _, pos = expect(rb'init: shutdown synced', pos)
    process.wait(timeout=30)
    if process.returncode:
        raise RuntimeError(f'reboot failed: {process.returncode}')
    print('\nconsole gate PASS: script startup, tty/accounts/fenv, orphans, Ctrl-Z/bg/fg/Ctrl-C, crash throttle, shutdown')
finally:
    log.close(); selector.close()
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill(); process.wait()
