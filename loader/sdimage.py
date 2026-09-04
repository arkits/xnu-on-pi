#!/usr/bin/env python3
"""Build a Pi 5 MBR/FAT32 SD image using only the Python standard library.

Writes a regular image file, never a block device. Flash that file with dd.
"""
import argparse
import hashlib
from pathlib import Path
import struct
import tempfile

SECTOR = 512
PARTITION_START = 2048
PARTITION_SECTORS = 262144  # 128 MiB; entire disk image is 129 MiB.
RESERVED = 32
FAT_SECTORS = 2048
DATA_START = RESERVED + 2 * FAT_SECTORS
CLUSTERS = PARTITION_SECTORS - DATA_START  # One sector per cluster.

CONFIG = b"""[pi5]
kernel=loader.img
kernel_address=0x80000
device_tree=pi5.dtb
device_tree_address=0x10000000
enable_uart=1
uart_2ndstage=1
auto_initramfs=0
camera_auto_detect=0
display_auto_detect=0
"""


def long_name_entries(name: str, alias: bytes):
    """VFAT UTF-16 entries preceding an 8.3 alias, in on-disk order."""
    checksum = 0
    for byte in alias:
        checksum = (((checksum & 1) << 7) + (checksum >> 1) + byte) & 0xff
    encoded = name.encode('utf-16le')
    units = list(struct.unpack('<' + 'H' * (len(encoded) // 2), encoded)) + [0]
    units += [0xffff] * (-len(units) % 13)
    result = bytearray()
    count = len(units) // 13
    for ordinal in range(count, 0, -1):
        entry = bytearray(32)
        entry[0] = ordinal | (0x40 if ordinal == count else 0)
        entry[11] = 0x0f
        entry[13] = checksum
        for offset, unit in zip((1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30),
                                units[(ordinal - 1) * 13:ordinal * 13]):
            struct.pack_into('<H', entry, offset, unit)
        result.extend(entry)
    return result


def directory_entry(name: bytes, cluster: int, size: int, attributes=0x20):
    entry = bytearray(32)
    entry[:11] = name
    entry[11] = attributes
    for offset in (16, 18, 24):
        struct.pack_into('<H', entry, offset, 0x21)  # 1980-01-01
    struct.pack_into('<H', entry, 20, cluster >> 16)
    struct.pack_into('<HI', entry, 26, cluster & 0xffff, size)
    return entry


def create_image(loader: Path, dtb: Path, output: Path, overlays: Path):
    payload = loader.read_bytes()
    tree = dtb.read_bytes()
    if not payload or len(payload) >= 0x2000000 - 0x80000:
        raise ValueError('loader must be nonempty and fit below the XNU load address')
    if len(tree) < 40 or tree[:4] != bytes.fromhex('d00dfeed'):
        raise ValueError('expected a compiled Pi 5 DTB')
    if struct.unpack_from('>I', tree, 4)[0] != len(tree) or b'brcm,bcm2712\0' not in tree:
        raise ValueError('DTB size or BCM2712 identity is invalid')
    files = [(b'LOADER  IMG', payload), (b'CONFIG  TXT', CONFIG), (b'PI5     DTB', tree)]
    overlay_files = [('bcm2712d0.dtbo', b'BCM271~1DTB'), ('overlay_map.dtb', b'OVERLA~1DTB')]
    for name, alias in overlay_files:
        blob = (overlays / name).read_bytes()
        if len(blob) < 40 or blob[:4] != bytes.fromhex('d00dfeed') or struct.unpack_from('>I', blob, 4)[0] != len(blob):
            raise ValueError(f'invalid firmware overlay blob: {name}')
        files.append((alias, blob))
    used = 2 + sum((len(data) + SECTOR - 1) // SECTOR for _, data in files)
    if used > CLUSTERS:
        raise ValueError('boot files exceed the FAT32 volume')

    mbr = bytearray(SECTOR)
    # CHS fields are saturated; firmware uses the LBA fields.
    struct.pack_into('<B3sB3sII', mbr, 446, 0x80, b'\xfe\xff\xff', 0x0c,
                     b'\xfe\xff\xff', PARTITION_START, PARTITION_SECTORS)
    mbr[510:512] = b'\x55\xaa'
    boot = bytearray(SECTOR)
    boot[:11] = b'\xeb\x58\x90XNUONPI '
    struct.pack_into('<HBHBHHBHHHII', boot, 11, SECTOR, 1, RESERVED, 2,
                     0, 0, 0xf8, 0, 63, 255, PARTITION_START, PARTITION_SECTORS)
    struct.pack_into('<IHHIHH', boot, 36, FAT_SECTORS, 0, 0, 2, 1, 6)
    boot[64] = 0x80
    boot[66] = 0x29
    boot[67:71] = hashlib.sha256(b''.join(data for _, data in files)).digest()[:4]
    boot[71:82] = b'XNUPI5     '
    boot[82:90] = b'FAT32   '
    boot[510:512] = b'\x55\xaa'
    fsinfo = bytearray(SECTOR)
    struct.pack_into('<I', fsinfo, 0, 0x41615252)
    struct.pack_into('<III', fsinfo, 484, 0x61417272, CLUSTERS - used, used + 2)
    struct.pack_into('<I', fsinfo, 508, 0xaa550000)
    fat = bytearray(FAT_SECTORS * SECTOR)
    struct.pack_into('<IIII', fat, 0, 0x0ffffff8, 0xffffffff, 0x0fffffff, 0x0fffffff)
    directory = directory_entry(b'XNUPI5     ', 0, 0, 8)
    overlay_directory = directory_entry(b'.          ', 3, 0, 0x10)
    overlay_directory += directory_entry(b'..         ', 0, 0, 0x10)
    next_cluster = 4
    extents = []
    for index, (name, data) in enumerate(files, start=1):
        count = (len(data) + SECTOR - 1) // SECTOR
        first = next_cluster
        for cluster in range(first, first + count):
            following = cluster + 1 if cluster + 1 < first + count else 0x0fffffff
            struct.pack_into('<I', fat, cluster * 4, following)
        entry = directory_entry(name, first, len(data))
        if index <= 3:
            directory += entry
        else:
            overlay_directory += long_name_entries(overlay_files[index - 4][0], name)
            overlay_directory += entry
        extents.append((DATA_START + first - 2, data))
        next_cluster += count
    directory += directory_entry(b'OVERLAYS   ', 3, 0, 0x10)
    assert len(directory) < SECTOR and len(overlay_directory) < SECTOR
    directory += bytes(SECTOR - len(directory))
    overlay_directory += bytes(SECTOR - len(overlay_directory))

    output.parent.mkdir(parents=True, exist_ok=True)
    if output.is_symlink() or (output.exists() and not output.is_file()):
        raise ValueError('output must be a regular file, never a device or symlink')
    if output.resolve() in (loader.resolve(), dtb.resolve(),
                            *(overlays.joinpath(name).resolve() for name, _ in overlay_files)):
        raise ValueError('output must not overwrite an input')
    # Build alongside the destination, then replace only the completed image.
    with tempfile.TemporaryDirectory(prefix='sdimage-', dir=output.parent) as temporary:
        staged = Path(temporary) / 'sdcard.img'
        with staged.open('xb') as image:
            image.truncate((PARTITION_START + PARTITION_SECTORS) * SECTOR)
            image.write(mbr)

            def write_sector(sector, data):
                image.seek((PARTITION_START + sector) * SECTOR)
                image.write(data)

            for sector in (0, 6):
                write_sector(sector, boot)
                write_sector(sector + 1, fsinfo)
            write_sector(RESERVED, fat)
            write_sector(RESERVED + FAT_SECTORS, fat)
            write_sector(DATA_START, directory)
            write_sector(DATA_START + 1, overlay_directory)
            for sector, data in extents:
                write_sector(sector, data)
        staged.replace(output)
    print(f'{output}: 129 MiB, MBR + FAT32; loader.img, config.txt, pi5.dtb, D0 overlay + map')
    print(f'DTB SHA256: {hashlib.sha256(tree).hexdigest()}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--loader', type=Path, required=True)
    parser.add_argument('--dtb', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--overlays', type=Path, help='default: overlays beside the DTB')
    args = parser.parse_args()
    try:
        create_image(args.loader, args.dtb, args.output, args.overlays or args.dtb.parent / 'overlays')
    except (OSError, ValueError) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()
