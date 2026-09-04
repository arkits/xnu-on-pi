#!/usr/bin/env python3
"""Exercise the production FDT reader and verify the generated FAT image.

All compiler and image outputs live in a temporary directory. Optional --dtb
also parses an official Pi 5 firmware DTB (its RAM size is a placeholder).
"""
import argparse
import importlib.util
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True


def u32(*values):
    return struct.pack('>' + 'I' * len(values), *values)


def cstr(text):
    return text.encode() + b'\0'


def ranges(items, size_cells=2):
    result = b''
    for start, length in items:
        result += u32(start >> 32, start & 0xffffffff)
        result += u32(length >> 32, length & 0xffffffff) if size_cells == 2 else u32(length)
    return result


def fixture(*, pi5=True, banks=None, reserved=(), memreserve=(), affinity=None,
            method='smc', compatible=None, extra=(), size_cells=2):
    strings = bytearray()
    offsets = {}

    def node(name, props=(), children=()):
        result = u32(1) + cstr(name)
        result += bytes(-len(result) % 4)
        for key, data in props:
            if key not in offsets:
                offsets[key] = len(strings)
                strings.extend(cstr(key))
            result += u32(3, len(data), offsets[key]) + data + bytes(-len(data) % 4)
        return result + b''.join(children) + u32(2)

    cpu_nodes = []
    for i in range(4):
        cpu_nodes.append(node(f'cpu@{i}', [('enable-method', cstr('psci' if pi5 else 'spin-table')),
            ('device_type', cstr('cpu')), ('reg', u32(affinity if i == 3 and affinity is not None else i << (8 if pi5 else 0)))]))
    children = [node('cpus', [('#address-cells', u32(1)), ('#size-cells', u32(0))], cpu_nodes)]
    if pi5:
        children.append(node('psci', [('compatible', cstr('arm,psci-1.0')), ('method', cstr(method))]))
    children.append(node('memory@0', [('device_type', cstr('memory')),
        ('reg', ranges(banks or [(0, 0x200000000 if pi5 else 0x80000000)], size_cells))]))
    children.append(node('reserved-memory', [('#address-cells', u32(2)), ('#size-cells', u32(size_cells)), ('ranges', b'')],
        [node(f'firmware@{i}', [('reg', ranges([item], size_cells))]) for i, item in enumerate(reserved)]))
    structure = node('', [('compatible', cstr(compatible or ('brcm,bcm2712' if pi5 else 'brcm,bcm2711'))),
        ('#address-cells', u32(2)), ('#size-cells', u32(size_cells)), *extra], children) + u32(9)
    reservation_map = b''.join(struct.pack('>QQ', *r) for r in memreserve) + bytes(16)
    structure_start = 40 + len(reservation_map)
    strings_start = structure_start + len(structure)
    return u32(0xd00dfeed, strings_start + len(strings), structure_start, strings_start, 40, 17, 16, 0,
               len(strings), len(structure)) + reservation_map + structure + strings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--swiftc', default='swiftc')
    parser.add_argument('--dtb', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='pi-loader-tests-') as temporary:
        work = Path(temporary)
        harness = work / 'Harness.swift'
        harness.write_text('''@_silgen_name("fopen")
func openFile(_ path: UnsafePointer<CChar>, _ mode: UnsafePointer<CChar>) -> OpaquePointer?
@_silgen_name("fread")
func readFile(_ buffer: UnsafeMutableRawPointer, _ size: Int, _ count: Int, _ file: OpaquePointer) -> Int
@_silgen_name("fclose")
func closeFile(_ file: OpaquePointer) -> Int32
@_silgen_name("exit")
func exit(_ status: Int32) -> Never
func firmwareFail(_ message: StaticString) -> Never {
    print("ERROR: \\(message)")
    exit(2)
}
func reportFirmwareRange(_ kind: StaticString, _ address: UInt64, _ length: UInt64) {}
@main struct Test {
    static func main() {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 0x200000, alignment: 8)
        defer { buffer.deallocate() }
        let file = CommandLine.arguments[1].withCString { path in
            "rb".withCString { mode in openFile(path, mode) }
        }!
        let count = readFile(buffer, 1, 0x200000, file)
        _ = closeFile(file)
        let tree = FirmwareTree(UnsafeRawPointer(buffer), available: count)
        let info = tree.read(kernelBase: 0x02000000, pi5: CommandLine.arguments[2] == "5")
        print("\\(info.totalRAM) \\(info.usableEnd)")
    }
}
''')
        binary = work / 'firmware-test'
        subprocess.run([args.swiftc, '-O', '-module-cache-path', str(work / 'modules'),
            str(ROOT / 'Firmware.swift'), str(harness), '-o', str(binary)], check=True)
        cases = [
            ('8 GiB', fixture(), (0x200000000, 0x200000000), True),
            ('Pi 4 mixed cells', fixture(pi5=False, size_cells=1), (0x80000000, 0x80000000), False),
            ('reserved-memory hole', fixture(reserved=[(0x30000000, 4096)]), (0x200000000, 0x30000000), True),
            ('memreserve hole', fixture(memreserve=[(0x40000000, 4096)]), (0x200000000, 0x40000000), True),
            ('high reservation', fixture(reserved=[(0x180000000, 4096)]), (0x200000000, 0x180000000), True),
            ('low firmware', fixture(reserved=[(0, 0x80000)]), (0x200000000, 0x200000000), True),
            ('discontiguous RAM', fixture(banks=[(0, 0x40000000), (0x100000000, 0x1c0000000)]), (0x200000000, 0x40000000), True),
            ('board mismatch', fixture(compatible='brcm,bcm2711'), None, True),
            ('wrong PSCI conduit', fixture(method='hvc'), None, True),
            ('wrong affinity', fixture(affinity=3), None, True),
            ('duplicate CPU', fixture(affinity=0), None, True),
            ('reserved kernel address', fixture(reserved=[(0x1ffffff, 4096)]), None, True),
            ('overlapping RAM', fixture(banks=[(0, 0x80000000), (0, 0x80000000)]), None, True),
            ('range overflow', fixture(banks=[(0xffffffffffff0000, 0x10000)]), None, True),
            ('truncated header', b'1234', None, True),
            ('truncated blob', fixture()[:-1], None, True),
            ('unterminated property', fixture(extra=[('status', b'okay')]), None, True),
        ]
        for offset, value, name in [(8, 0xfffffff0, 'bad structure offset'), (12, 0xffffffff, 'bad strings offset'),
            (16, 41, 'unaligned reservations'), (20, 16, 'old version'), (36, 0xffffffff, 'oversized structure')]:
            malformed = bytearray(fixture())
            struct.pack_into('>I', malformed, offset, value)
            cases.append((name, malformed, None, True))
        for name, blob, expected, pi5 in cases:
            path = work / 'test.dtb'
            path.write_bytes(blob)
            result = subprocess.run([str(binary), str(path), '5' if pi5 else '4'], capture_output=True, text=True)
            if expected is None:
                assert result.returncode == 2 and 'ERROR:' in result.stdout, (name, result)
            else:
                assert result.returncode == 0, (name, result.stdout, result.stderr)
                assert tuple(map(int, result.stdout.split())) == expected, (name, result.stdout)
        if args.dtb:
            subprocess.run([str(binary), str(args.dtb.resolve()), '5'], check=True)
        print(f'FDT PASS: {len(cases)} valid/malformed fixtures' + (' + official Pi 5 DTB' if args.dtb else ''))

        spec = importlib.util.spec_from_file_location('sdimage', ROOT / 'sdimage.py')
        sd = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sd)
        loader = work / 'loader.img'
        loader.write_bytes(bytes(range(256)) * 7)
        dtb = work / 'pi5.dtb'
        dtb.write_bytes(fixture())
        image = work / 'sdcard.img'
        sd.create_image(loader, dtb, image)
        disk = image.read_bytes()
        sd.create_image(loader, dtb, image)
        assert disk == image.read_bytes(), 'image rebuild must be deterministic'
        assert disk[510:512] == b'\x55\xaa'
        start, sectors = struct.unpack_from('<II', disk, 454)
        assert start == 2048 and len(disk) == (start + sectors) * 512
        volume = disk[start * 512:]
        assert volume[:512] == volume[6 * 512:7 * 512]
        assert volume[512:1024] == volume[7 * 512:8 * 512]
        fat_start = struct.unpack_from('<H', volume, 14)[0]
        fat_sectors = struct.unpack_from('<I', volume, 36)[0]
        fat = volume[fat_start * 512:(fat_start + fat_sectors) * 512]
        assert fat == volume[(fat_start + fat_sectors) * 512:(fat_start + 2 * fat_sectors) * 512]
        data_start = fat_start + 2 * fat_sectors
        directory = volume[data_start * 512:(data_start + 1) * 512]
        for index, expected in enumerate([loader.read_bytes(), sd.CONFIG, dtb.read_bytes()], start=1):
            entry = index * 32
            cluster = (struct.unpack_from('<H', directory, entry + 20)[0] << 16) | struct.unpack_from('<H', directory, entry + 26)[0]
            size = struct.unpack_from('<I', directory, entry + 28)[0]
            contents = bytearray()
            while cluster < 0x0ffffff8:
                sector = data_start + cluster - 2
                contents.extend(volume[sector * 512:(sector + 1) * 512])
                cluster = struct.unpack_from('<I', fat, cluster * 4)[0]
            assert contents[:size] == expected
        link = work / 'link.img'
        link.symlink_to(image)
        try:
            sd.create_image(loader, dtb, link)
        except ValueError:
            pass
        else:
            raise AssertionError('symlink output was accepted')
        print('SD image PASS: MBR, FAT copies, backup sectors, file chains, contents, rebuild, output guard')


if __name__ == '__main__':
    main()
