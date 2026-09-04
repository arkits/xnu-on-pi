#!/usr/bin/env python3
"""Create a raw, page-aligned HFS+ root volume from a staging directory."""
import argparse
import pathlib
import struct
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--tree', type=pathlib.Path, default=root / 'build/root/tree')
parser.add_argument('--output', type=pathlib.Path, default=root / 'build/root/root.hfs')
parser.add_argument('--size', default='8m')
args = parser.parse_args()
if not (args.tree / 'sbin/launchd').is_file():
    parser.error('the staging tree must contain sbin/launchd')
args.output.parent.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(prefix='hfs-', dir=args.output.parent) as temporary:
    dmg = pathlib.Path(temporary) / 'root.dmg'
    subprocess.run(['hdiutil', 'create', '-size', args.size, '-fs', 'HFS+',
                    '-volname', 'XNURoot', '-layout', 'NONE', '-format', 'UDRW',
                    '-srcfolder', str(args.tree.resolve()), str(dmg)],
                   check=True, timeout=180)
    data = dmg.read_bytes()
    if data[1024:1026] != b'H+':
        raise ValueError('expected an HFS+ volume without a partition map')
    block_size, blocks = struct.unpack_from('>II', data, 1064)
    size = block_size * blocks
    if not size or size > len(data) or size % 4096:
        raise ValueError('invalid HFS+ volume bounds or page alignment')
    # Strip any container footer; md0 must see only the volume's sectors.
    raw = pathlib.Path(temporary) / 'root.hfs'
    raw.write_bytes(data[:size])
    raw.replace(args.output)
print(f'{args.output}: {size} bytes, HFS+ allocation block {block_size}')
