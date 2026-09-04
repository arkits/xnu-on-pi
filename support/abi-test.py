#!/usr/bin/env python3
"""Boot a probe image, require its ordered markers, and stop our QEMU child."""
import argparse
import pathlib
import selectors
import subprocess
import time

root = pathlib.Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--image', type=pathlib.Path, default=root / 'loader/build/loader.img')
parser.add_argument('--log', type=pathlib.Path, default=root / 'build/abi-boot.log')
parser.add_argument('--timeout', type=float, help='seconds; default 240 static/dyld / 1200 dynamic')
parser.add_argument('--gdb', type=int, help='listen on a local QEMU GDB port')
parser.add_argument('--stage', choices=['static', 'dyld', 'dynamic'], default='dynamic')
args = parser.parse_args()
if args.timeout is None:
    args.timeout = 1200 if args.stage == 'dynamic' else 240
markers = [b'BSD root: md0', b'ABI stage 1 PASS:']
if args.stage != 'static':
    markers += [b'ABI dyld files PASS: cache=none images=9', b'ABI stage 2 PASS:']
if args.stage == 'dynamic':
    markers += [f'ABI stage {n} PASS:'.encode() for n in range(3, 9)]
    markers += [b'ABI unbound fork/exec PASS: cycles=1024',
                b'ABI bound fork/exec PASS: cycles=1024 per-cpu=256',
                b'ABI SMP fork/exec PASS: mask=0xf cycles=2048 unbound=1024 bound=1024']
command = ['qemu-system-aarch64', '-M', 'raspi4b', '-kernel', str(args.image),
           '-dtb', str(root / 'loader/firmware/bcm2711-rpi-4-b.dtb'),
           '-display', 'none', '-serial', 'stdio', '-monitor', 'none', '-no-reboot']
if args.gdb:
    command += ['-gdb', f'tcp:127.0.0.1:{args.gdb}']
with args.log.open('wb') as log:
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, bufsize=0)
    selector = selectors.DefaultSelector()
    selector.register(process.stdout, selectors.EVENT_READ)
    transcript = bytearray()
    panic_at = None
    success_at = None
    deadline = time.monotonic() + args.timeout
    try:
        while time.monotonic() < deadline:
            for key, _ in selector.select(timeout=0.5):
                data = key.fileobj.read(16384)
                if data:
                    log.write(data)
                    log.flush()
                    transcript.extend(data)
                    print(data.decode(errors='replace'), end='', flush=True)
            if b'panic(cpu' in transcript or b'ABI FAIL' in transcript:
                panic_at = panic_at or time.monotonic()
            if panic_at is not None and time.monotonic() - panic_at >= 3:
                raise RuntimeError(f'guest failure; inspect {args.log}')
            if process.poll() is not None:
                raise RuntimeError(f'QEMU exited with {process.returncode}')
            complete = transcript[:transcript.rfind(b'\n') + 1]
            positions = [complete.find(marker) for marker in markers]
            if min(positions) >= 0:
                if positions != sorted(positions):
                    raise RuntimeError('probe stages completed out of order')
                if not all(f'BCM2711CPU: registered CPU {cpu}'.encode() in transcript
                           for cpu in range(4)):
                    raise RuntimeError('missing CPU registration')
                success_at = success_at or time.monotonic()
                if time.monotonic() - success_at >= 2 and panic_at is None:
                    print(f'\n{args.stage} gate passed; log: {args.log}')
                    break
        else:
            missing = [m.decode() for m in markers if m not in transcript]
            raise TimeoutError(f'missing {missing}; inspect {args.log}')
    finally:
        selector.close()
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
