# Raspberry Pi loader

`BOARD=bcm2711` boots XNU and the HFS RAM root on QEMU's `raspi4b`.
`BOARD=bcm2712 DIAGNOSTIC=0` builds the corresponding real Raspberry Pi 5
candidate. It uses the firmware FDT, GIC-400, PL011, and PSCI to start the same
kernel-to-launchd-to-shell path. `BOARD=bcm2712` still defaults to the smaller
standalone loader diagnostic unless `DIAGNOSTIC=0` is explicit.

## Build the Pi 5 shell SD image

Run from the project root. The tools are the existing XNU build environment,
Embedded Swift toolchain, `clang`, `ld.lld`, `llvm-objcopy`, Python 3, and
`curl`. The loader was checked with
Swift development snapshot 2026-08-30. The image builder has no third-party
Python dependencies and does not mount images or access raw disks.

```sh
cd /Users/tansanrao/work/xnu-on-pi
mkdir -p loader/build/firmware/overlays
firmware_revision=2768f6105ab38838934f9cfb3c5e5c16326d8a01
curl -fL --retry 3 \
  "https://raw.githubusercontent.com/raspberrypi/firmware/$firmware_revision/boot/bcm2712-rpi-5-b.dtb" \
  -o loader/build/firmware/bcm2712-rpi-5-b.dtb
for overlay in bcm2712d0.dtbo overlay_map.dtb; do
  curl -fL --retry 3 \
    "https://raw.githubusercontent.com/raspberrypi/firmware/$firmware_revision/boot/overlays/$overlay" \
    -o "loader/build/firmware/overlays/$overlay"
done

make -f support/kernel.mk BOARD=BCM2712

# Build this once if build/root/console.hfs does not already exist.
make -f support/console.mk root

make -C loader BOARD=bcm2712 DIAGNOSTIC=0 \
  ROOT_IMAGE=../build/root/console.hfs \
  DTB=build/firmware/bcm2712-rpi-5-b.dtb sdcard
```

If the Embedded Swift compiler is not the default, append:

```sh
SWIFTC=/Users/tansanrao/Library/Developer/Toolchains/swift-DEVELOPMENT-SNAPSHOT-2026-08-30-a.xctoolchain/usr/bin/swiftc
```

The output is `loader/build/bcm2712/xnu/sdcard.img`, a 129 MiB disk
image with an MBR and one 128 MiB FAT32 partition. Rebuilding replaces this
regular image file atomically. The build prints the DTB's SHA256 for your log.
You can also supply a `bcm2712-rpi-5-b.dtb` and the two overlays from a working
Pi 5 OS installation. `OVERLAYS` defaults to the `overlays` directory beside
the supplied DTB and can be overridden on the make command line.
The official DTB tested during development had SHA256
`399caff4dcf03c55e20b6a4a7907dd8bd1c0cc42a9fc79e0b3b2ad4f7511585a`.
The commands pin the tested firmware revision. The D0 overlay's SHA256 is
`b73210c9256ff4b4963365f9acc49c0f7449f17eeddf21355e23dd011da899ec`,
and the overlay map's is
`8c3a5e0c5e6f22490fae73bcdd99f7cb71c2e0e4cf693ad621b0f180b74c9bbe`.

The FAT partition contains `loader.img`, `pi5.dtb` (the supplied DTB),
`overlays/bcm2712d0.dtbo`, `overlays/overlay_map.dtb`, and this `config.txt`:

```ini
[pi5]
kernel=loader.img
kernel_address=0x80000
device_tree=pi5.dtb
device_tree_address=0x10000000
enable_uart=1
auto_initramfs=0
camera_auto_detect=0
display_auto_detect=0
```

The DTB is placed at 256 MiB so firmware cannot put it in the loader's BSS,
stack, or embedded payload area below 32 MiB. Pi 5's normal EEPROM bootloader
supplies its firmware/PSCI stage; no custom `armstub` is supplied. The card
needs an existing working Pi 5 EEPROM boot configuration that includes SD boot.

Firmware automatically selects the D0 overlay when needed. Its UART10
interrupt is SPI 120 (INTID 152), while C1 uses SPI 121 (INTID 153).
The loader reads that interrupt from the firmware FDT and translates it
into XNU's Apple device tree. Diagnostic mode prints `UART RX INTID`. Keep
the D0 overlay on the card: without it, the base DTB describes the wrong
receive interrupt on D0 even though polled UART output still works.

## Flash with dd

This overwrites the selected card's partition table and data. Identify the
whole removable card by its size/model before substituting the device name.
No flash command is part of `make`.

On macOS:

```sh
diskutil list external physical
# Substitute the card's disk number in all three commands below.
diskutil unmountDisk /dev/diskN
sudo dd if=loader/build/bcm2712/xnu/sdcard.img of=/dev/rdiskN bs=4m
sync
diskutil eject /dev/diskN
```

Press Ctrl-T during macOS `dd` to request progress. Use a whole-disk name such
as `disk4`; the `s1` suffix identifies a partition and is unsuitable here.

On Linux:

```sh
lsblk -o NAME,SIZE,MODEL,TRAN,TYPE,MOUNTPOINTS
# Unmount every mounted partition listed for the selected card first.
# Example for a card with two mounted partitions:
sudo umount /dev/sdX1 /dev/sdX2
sudo dd if=loader/build/bcm2712/xnu/sdcard.img of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

For an internal Linux SD reader the whole-card name may be `/dev/mmcblkN`
and its partitions `/dev/mmcblkNp1`, etc. Choose the names shown by `lsblk`.
The rest of a larger SD card remains unallocated by this image.

## Test the Pi 5

1. With the Pi powered off, connect a Raspberry Pi Debug Probe or a 3.3 V USB
   UART adapter to the dedicated three-pin debug UART connector. Connect
   adapter RX to Pi TX, adapter TX to Pi RX, and common ground. Leave adapter
   power disconnected and power the Pi normally through USB-C.
2. Open the adapter's serial port at **115200 baud, 8 data bits, no parity,
   one stop bit, no hardware/software flow control**. On macOS, find it with
   `ls /dev/cu.usb*`; for example, `screen /dev/cu.usbmodemXXXX 115200`.
3. Insert the flashed card and power on. Keep the serial transcript starting
   before power-on so it includes firmware messages.
4. Expect `BCM2712 Pi 5 loader` and `Entering XNU`. The next useful
   checkpoints are:

   ```text
   BCM2712CPU: registered CPU 3 (MPIDR 0x300)
   BCM2712Serial: PL011 RX/timeout IRQ ready
   hfs: mounted XNURoot on device b(1, 0)
   com.apple.launchd[1]: launchd PID 1: bootstrap and job supervisor ready
   darwin#
   ```

5. At `darwin#`, run `echo PI5_SHELL_PASS`, `uname -a`, and
   `/bin/launchctl list`. Input should echo once. Disable terminal local echo
   if characters appear twice. Exit `screen` with Ctrl-A, then backslash, and
   confirm.

The RAM figure comes from the firmware-updated DTB. It should reflect the
8 GiB board's advertised RAM, which may exclude firmware carve-outs. This
first shell candidate is not a destructive RAM test. The usable XNU range is
conservatively clipped at the first RAM-bank boundary or static reservation
above 32 MiB. It therefore uses just under 1 GiB on the observed 8-GiB board;
full use of the discontiguous RAM banks remains future kernel work.

If boot stops, retain the first XNU line and the last 30 lines before the stop.
If a `loader:` error appears, retain it; diagnostic mode can report the
firmware memory map. If there is no serial output, first verify the cable/port,
SD boot with a known-working
Pi OS card, and the EEPROM UART setting. This image has no HDMI console. Send
the complete transcript so the failing checkpoint can be corrected.

## Build the standalone Pi 5 loader diagnostic

Use this smaller image to recheck firmware handoff, FDT parsing, PSCI, and UART
without entering XNU:

```sh
make -C loader BOARD=bcm2712 DIAGNOSTIC=1 \
  DTB=build/firmware/bcm2712-rpi-5-b.dtb sdcard
```

It produces `loader/build/bcm2712/diagnostic/sdcard.img`. A successful boot
prints `LOADER TEST PASS: firmware parsed; UART echo ready. XNU not started.`
This mode also prints the firmware entry EL, FDT address, RAM and reservation
ranges, usable XNU range, UART INTID, PSCI version, and counter frequency.
For firmware overlay-loading messages, add `uart_2ndstage=1` to the card's
`config.txt`.

## Pi 4 QEMU regression

Using the already-built kernel and console root:

```sh
make -C loader BOARD=bcm2711 TEST_ENTROPY=1 ROOT_IMAGE=../build/root/console.hfs run
```

The existing default output remains `loader/build/loader.img`, so the existing
console gate also works:

```sh
make -C loader BOARD=bcm2711 TEST_ENTROPY=1 ROOT_IMAGE=../build/root/console.hfs all
python3 support/console-test.py --no-sockets
```

If the kernel/root need rebuilding, use the existing project build flow:

```sh
make -f support/console.mk all
make -f support/console.mk root
```

The loader now derives usable memory from QEMU's supplied FDT too. With the
current bundled DTB/QEMU, that reports 960 MiB rather than the previous
hardcoded 2 GiB. Four-core startup and the console shell were verified with
that range. `DIAGNOSTIC=1` also works on QEMU and outputs to
`loader/build/bcm2711/diagnostic/`.

## Checks and current validation

The loader reserves a 512 KiB volatile panic buffer below the 32 MiB XNU
managed-memory base and describes it using `pram/reg` and
`chosen/embedded-panic-log-size`. The linker includes it in the runtime overlap
check. XNU uses its existing panic-header and serial reporting path; firmware
does not preserve or extract this buffer across boots.

`ABI_TEST=1` enables XNU's development-only CPU binding interface for the ABI
stress image. Normal console images leave it disabled.

```sh
python3 loader/test-loader.py \
  --dtb loader/build/firmware/bcm2712-rpi-5-b.dtb \
  --d0-overlay loader/build/firmware/overlays/bcm2712d0.dtbo
```

The tests compile the production FDT reader on the host, exercise 8 GiB,
discontiguous/high memory, reservations, and malformed inputs, then verify
MBR/FAT file chains, overlay long filenames, and image contents. With
`--d0-overlay`, the test uses `fdtoverlay` to apply the official overlay and
checks that the production FDT reader selects INTID 152. All test outputs
use temporary files.
The loader/FDT tests and the Pi 4 QEMU launchd shell regression pass. The Pi 5
loader diagnostic and the full XNU-to-launchd-to-interactive-shell path have
passed on real Pi 5 D0 hardware. Candidate 12's firmware-derived INTID 152
restores UART input. The hardware console probe passes console descriptors,
foreground tty, filesystem I/O, floating-point state, Mach bootstrap, and
fork/exec; launchd also respawns the shell after exit 23. The recorded run
and exact image hashes are in `_archive/xnu-bcm2712-real-hardware-bringup.md`.
Normal images start `/sbin/launchd` directly and omit the temporary static
PID-1 wrapper, syscall/exception traces, and dyld logging overrides.

## References

- [Raspberry Pi firmware configuration](https://www.raspberrypi.com/documentation/computers/config_txt.html)
- [Pi 5 firmware handoff and PSCI](https://trustedfirmware-a.readthedocs.io/en/latest/plat/rpi5.html)
- [BCM2712 hardware device tree](https://github.com/raspberrypi/linux/blob/rpi-6.18.y/arch/arm64/boot/dts/broadcom/bcm2712.dtsi)
- [Flattened device tree format](https://devicetree-specification.readthedocs.io/en/stable/flattened-format.html)

Hardware loaders now require RNG200 for the initial random seed. QEMU does not
model that device: its Pi 4 test builds must explicitly set `TEST_ENTROPY=1`,
which prints an insecure test-seed warning. Pi 5 builds reject that option.
See `support/entropy.md` for entropy integration and hardware test instructions.
