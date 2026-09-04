#!/usr/bin/env python3
"""Exercise the guest's plist parser on the host, without daemon operations."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'launchd/launchd/src'
SDK = '/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk'
with tempfile.TemporaryDirectory(prefix='launchd-plist-') as directory:
    tmp = Path(directory)
    wrapper = tmp / 'parser-test.c'
    wrapper.write_text('#define main unused_launchctl_main\n#include "launchctl_standalone.c"\n'
                       '#undef main\nint main(int argc, char **argv) {\n'
                       'if (argc != 2) return 2;\n'
                       'launch_data_t job = read_plist(argv[1]);\n'
                       'if (!job) return 1; launch_data_free(job); return 0; }\n')
    expat = ROOT / 'expat/expat/lib'
    binary = tmp / 'parser-test'
    subprocess.run(['xcrun', 'clang', '-isysroot', SDK, '-DXNU_ON_PI=1',
                    '-ffunction-sections', '-Os', '-Wno-deprecated-declarations',
                    '-I' + str(SRC), '-I' + str(expat), '-I' + str(ROOT / 'expat'), '-I' + str(ROOT / 'hfs/core'),
                    '-DHAVE_EXPAT_CONFIG_H', str(wrapper), str(SRC / 'liblaunch.c'),
                    *[str(expat / (n + '.c')) for n in ['xmlparse', 'xmlrole', 'xmltok']],
                    '-Wl,-dead_strip', '-o', str(binary)], check=True)
    subprocess.run([binary, ROOT / 'userspace/LaunchDaemons/org.xnu-on-pi.console.plist'], check=True)
    fixtures = {
        'valid entities and nested values': ('<plist version="1.0"><dict><key>Label</key><string>a&amp;b</string><key>Args</key><array><string></string><integer>-5</integer><true/><dict/></array></dict></plist>', 0),
        'duplicate key': ('<plist><dict><key>X</key><true/><key>X</key><false/></dict></plist>', 1),
        'case insensitive duplicate': ('<plist><dict><key>X</key><true/><key>x</key><false/></dict></plist>', 1),
        'missing value': ('<plist><dict><key>X</key></dict></plist>', 1),
        'value without key': ('<plist><dict><string>X</string></dict></plist>', 1),
        'scalar child': ('<plist><dict><key>X</key><string><true/></string></dict></plist>', 1),
        'integer overflow': ('<plist><dict><key>X</key><integer>9999999999999999999999</integer></dict></plist>', 1),
        'unsupported date': ('<plist><dict><key>X</key><date>2026-09-04</date></dict></plist>', 1),
        'entity declaration': ('<!DOCTYPE plist [<!ENTITY x "text">]><plist><dict/></plist>', 1),
        'truncated XML': ('<plist><dict>', 1),
        'depth limit': ('<plist><dict><key>X</key>' + '<array>'*32 + '</array>'*32 + '</dict></plist>', 1),
        'multiple roots': ('<plist><dict/><dict/></plist>', 1),
    }
    for name, (xml, expected) in fixtures.items():
        path = tmp / 'fixture.plist'
        path.write_text(xml)
        result = subprocess.run([binary, path], capture_output=True)
        if result.returncode != expected:
            raise RuntimeError(f'{name}: expected {expected}, got {result.returncode}: {result.stderr!r}')
        print('PASS', name)
