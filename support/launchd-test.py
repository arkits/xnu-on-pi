#!/usr/bin/env python3
"""Boot launchd, exercise the console shell, and require KeepAlive respawn."""
import argparse
from pathlib import Path
import re
import selectors
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--log', type=Path, default=ROOT / 'build/launchd-boot.log')
parser.add_argument('--timeout', type=float, default=240)
args = parser.parse_args()
command = ['qemu-system-aarch64', '-M', 'raspi4b', '-kernel', str(ROOT / 'loader/build/loader.img'),
           '-dtb', str(ROOT / 'loader/firmware/bcm2711-rpi-4-b.dtb'), '-display', 'none',
           '-serial', 'stdio', '-monitor', 'none', '-no-reboot']
process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, bufsize=0)
selector = selectors.DefaultSelector()
selector.register(process.stdout, selectors.EVENT_READ)
transcript = bytearray()
state = 0
first_pid = None
start = time.monotonic()

def send(command):
    process.stdin.write(command.encode() + b'\n')
    process.stdin.flush()

try:
    with args.log.open('wb') as log:
        while time.monotonic() - start < args.timeout:
            for key, _ in selector.select(0.25):
                data = key.fileobj.read(16384)
                if data:
                    log.write(data); log.flush(); transcript.extend(data)
                    print(data.decode(errors='replace'), end='', flush=True)
            output = transcript.replace(b'\r', b'')
            if process.poll() is not None:
                raise RuntimeError(f'QEMU exited: {process.returncode}')
            if b'panic(cpu' in output or b'CONSOLE FAIL:' in output or b'EXC_GUARD AST' in output:
                raise RuntimeError('guest failure')
            if re.search(rb'com\.apple\.launchctl\.System\[\d+\]: Exited with exit code: [1-9]', output):
                raise RuntimeError('launchctl bootstrap failed')
            if state == 0 and b'darwin# ' in output:
                send("printf 'SHELL_%s pid=%s ppid=%s\\n' ready \"$$\" \"$PPID\"; /bin/launchctl list; /usr/libexec/console-probe")
                state = 1
            elif state == 1:
                match = re.search(rb'SHELL_ready pid=(\d+) ppid=1\r?\n', output)
                if match and b'CONSOLE probe PASS' in output:
                    first_pid = int(match[1])
                    if not re.search(rb'\n' + str(first_pid).encode() + rb'\s+0\s+org.xnu-on-pi.console\r?\n', output):
                        raise RuntimeError('launchctl did not report the running shell')
                    send("printf 'SHELL_%s\\n' exiting; exit 23")
                    state = 2
            elif state == 2 and b'SHELL_exiting\n' in output:
                # Ignore the old prompt; wait for one printed after exit output.
                after = output.split(b'SHELL_exiting\n')[-1]
                if b'darwin# ' in after:
                    send("printf 'RESPAWN_%s pid=%s ppid=%s\\n' ready \"$$\" \"$PPID\"; /bin/launchctl list")
                    state = 3
            elif state == 3:
                match = re.search(rb'RESPAWN_ready pid=(\d+) ppid=1\r?\n', output)
                if match and int(match[1]) != first_pid:
                    if not re.search(rb'\n' + match[1] + rb'\s+5888\s+org.xnu-on-pi.console\r?\n', output):
                        continue
                    if b'launchd PID 1: bootstrap and job supervisor ready' not in output:
                        raise RuntimeError('missing real PID-1 launchd marker')
                    print('\nlaunchd console gate PASS: shell IO, Mach bootstrap, job listing, exit 23 and KeepAlive respawn')
                    break
        else:
            raise TimeoutError(f'launchd gate timed out in state {state}; see {args.log}')
finally:
    selector.close()
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill(); process.wait()
