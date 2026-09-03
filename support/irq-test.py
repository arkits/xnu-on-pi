#!/usr/bin/env python3
"""Run the opt-in BCM2711 console IRQ gate against an already-built loader."""
import argparse
import pathlib
import selectors
import subprocess
import time

root = pathlib.Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--image', type=pathlib.Path, default=root / 'loader/build/loader.img')
parser.add_argument('--log', type=pathlib.Path, default=root / 'build/bcm2711-irq-test.log')
parser.add_argument('--timeout', type=float, default=180)
parser.add_argument('--boot-only', action='store_true', help='verify normal four-CPU boot to root discovery')
args = parser.parse_args()
command = ['qemu-system-aarch64', '-M', 'raspi4b', '-kernel', str(args.image),
           '-dtb', str(root / 'loader/firmware/bcm2711-rpi-4-b.dtb'),
           '-display', 'none', '-serial', 'stdio', '-monitor', 'none', '-no-reboot']
with args.log.open('wb') as log:
    process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, bufsize=0)
    selector = selectors.DefaultSelector()
    selector.register(process.stdout, selectors.EVENT_READ)
    transcript = bytearray()
    sent = set()
    panic_at = None
    partial_at = None
    deadline = time.monotonic() + args.timeout
    try:
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError(f'QEMU exited with {process.returncode}')
            for key, _ in selector.select(timeout=0.5):
                data = key.fileobj.read(16384)
                if not data:
                    continue
                log.write(data)
                log.flush()
                transcript.extend(data)
                # Keep progress legible; the complete byte stream is in --log.
                print(data.decode(errors='replace'), end='', flush=True)
            if b'panic(cpu' in transcript or b'panic:' in transcript:
                panic_at = panic_at or time.monotonic()
            if panic_at is not None and time.monotonic() - panic_at > 3:
                raise RuntimeError('guest panic')
            for phase, line in [(1, b'irq-one\n'), (2, b'irq-two\n')]:
                marker = f'BCM2711 IRQ test: idle {phase} PASS'.encode()
                if phase not in sent and marker in transcript:
                    if phase == 2:
                        # A partial canonical line must leave cnread asleep;
                        # the second RX burst also exercises UART rearming.
                        process.stdin.write(b'irq-')
                        partial_at = time.monotonic()
                    else:
                        process.stdin.write(line)
                    process.stdin.flush()
                    sent.add(phase)
            if partial_at is not None and time.monotonic() - partial_at > 0.25:
                if b'cnread 2 woke' in transcript:
                    raise RuntimeError('canonical read woke before newline')
                process.stdin.write(b'two\n')
                process.stdin.flush()
                partial_at = None
            if args.boot_only and b'Apple_HFS</string></dict>' in transcript:
                required = [b'BCM2711Serial: PL011 RX/timeout IRQ ready']
                required += [f'BCM2711CPU: registered CPU {cpu}'.encode() for cpu in range(4)]
                if not all(marker in transcript for marker in required):
                    raise RuntimeError('root discovery without all CPU/serial drivers')
                if b'BCM2711 IRQ test:' in transcript:
                    raise RuntimeError('normal boot unexpectedly ran opt-in tests')
                print(f'\nNormal boot passed; log: {args.log}', flush=True)
                break
            if b'BCM2711 IRQ test: PASS' in transcript:
                if sent != {1, 2}:
                    raise RuntimeError('PASS without both input phases')
                print(f'\nIRQ gate passed; log: {args.log}', flush=True)
                break
        else:
            raise TimeoutError(f'IRQ gate timed out; inspect {args.log}')
    finally:
        selector.close()
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
