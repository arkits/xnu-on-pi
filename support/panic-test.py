#!/usr/bin/env python3
"""Require a readable PID-1 panic from a QEMU image missing the dynamic probe."""
import argparse
from pathlib import Path
import selectors
import subprocess
import time

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--image', type=Path, required=True)
parser.add_argument('--log', type=Path, default=root / 'build/panic-test.log')
parser.add_argument('--timeout', type=float, default=240)
args = parser.parse_args()
command = ['qemu-system-aarch64', '-M', 'raspi4b', '-kernel', str(args.image),
           '-dtb', str(root / 'loader/firmware/bcm2711-rpi-4-b.dtb'),
           '-display', 'none', '-serial', 'stdio', '-monitor', 'none', '-no-reboot']
process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, bufsize=0)
selector = selectors.DefaultSelector()
selector.register(process.stdout, selectors.EVENT_READ)
transcript = bytearray()
success_at = None
failure_at = None
markers = [b'ABI FAIL: static launcher execve returned', b'initproc failed to start',
           b'Panicked task ', b'Panicked thread:', b'** Stackshot Succeeded **']
try:
    with args.log.open('wb') as log:
        deadline = time.monotonic() + args.timeout
        while time.monotonic() < deadline:
            for key, _ in selector.select(0.25):
                data = key.fileobj.read(16384)
                if data:
                    log.write(data)
                    log.flush()
                    transcript.extend(data)
            if any(bad in transcript for bad in [b'Nested panic', b'gPanicBase is still not initialized',
                                                 b'Assertion failed: panic_info']):
                failure_at = failure_at or time.monotonic()
            if failure_at is not None and time.monotonic() - failure_at >= 5:
                raise RuntimeError(f'panic reporting failed; inspect {args.log}')
            if failure_at is None and all(marker in transcript for marker in markers):
                success_at = success_at or time.monotonic()
                if time.monotonic() - success_at >= 5:
                    print(f'Panic reporting PASS: original failure and backtrace, no recursion; {args.log}')
                    break
            if process.poll() is not None:
                if process.returncode == 0 and failure_at is None and success_at is not None:
                    print(f'Panic reporting PASS: original failure, backtrace, stackshot and clean reset; {args.log}')
                    break
                raise RuntimeError(f'QEMU exited before observation completed: {process.returncode}')
        else:
            raise TimeoutError(f'missing {[m.decode() for m in markers if m not in transcript]}; {args.log}')
finally:
    selector.close()
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
