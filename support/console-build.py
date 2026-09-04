#!/usr/bin/env python3
"""Build the script-driven init and release-matched console shell."""
import argparse
import json
from pathlib import Path
import subprocess

OBJECTS = {}

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build/console'
SDK = Path('/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
SH = ROOT / 'shell_cmds/sh'
COMMANDS = json.loads((ROOT / 'support/shell-commands.json').read_text())


def run(args, cwd=BUILD):
    subprocess.run([str(a) for a in args], cwd=cwd, check=True)


def compile_sources(sources, flags, directory):
    directory.mkdir(parents=True, exist_ok=True)
    objects = []
    for source in sources:
        obj = directory / (source.stem + '.o')
        run(['xcrun', 'clang', *FLAGS, *flags, '-MMD', '-c', source, '-o', obj])
        objects.append(obj)
    OBJECTS[directory.name] = [str(p) for p in objects]
    return objects


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('stage', choices=['objects', 'link', 'stage-root'])
args = parser.parse_args()
BUILD.mkdir(parents=True, exist_ok=True)
release = subprocess.check_output(['python3', str(ROOT / 'support/apple-sources.py'), '--versions'], text=True).split()[0]
FLAGS = ['-target', f'arm64-apple-macos{release}', '-mcpu=cortex-a72', '-isysroot', str(SDK),
         '-include', str(ROOT / 'support/runtime-compat.h'), '-DXNU_PLATFORM_MacOSX=1',
         '-DTARGET_OS_EXCLAVECORE=0', '-DTARGET_OS_EXCLAVEKIT=0', '-DXNU_ON_PI=1',
         '-I' + str(ROOT / 'build/runtime-headers/usr/include'),
         '-idirafter', str(ROOT / 'xnu/BUILD/obj/EXPORT_HDRS/bsd'),
         '-idirafter', str(ROOT / 'xnu/BUILD/obj/EXPORT_HDRS/osfmk'),
         '-idirafter', str(ROOT / 'xnu/libsyscall'),
         '-Os', '-g', '-std=gnu11', '-fblocks', '-fno-stack-check',
         '-Wno-deprecated-declarations']

if args.stage == 'objects':
    compile_sources([ROOT / 'Libsystem/standalone_fenv.c'], [], BUILD / 'extra')
    info = ROOT / 'Libinfo/lookup.subproj'
    compile_sources([info / (n + '.c') for n in ['file_module', 'si_data', 'ils', 'thread_data', 'standalone']],
                    ['-I' + str(info), '-I' + str(ROOT / 'Libinfo/Libinfo')], BUILD / 'info')
    flags = ['-Wall', '-Wextra', '-Werror']
    compile_sources([ROOT / 'userspace/init.c'], flags + ['-I' + str(ROOT / 'hfs/core')], BUILD / 'init')
    compile_sources([ROOT / 'userspace/console-probe.c'], flags, BUILD / 'probe')
    compile_sources([ROOT / 'userspace/random-probe.c'], flags, BUILD / 'rngprobe')
    shbuild = BUILD / 'shell'
    shbuild.mkdir(exist_ok=True)
    for tool in ['mknodes', 'mksyntax']:
        run(['xcrun', 'clang', '-isysroot', SDK, SH / (tool + '.c'), '-o', shbuild / tool])
    run([shbuild / 'mknodes', SH / 'nodetypes', SH / 'nodes.c.pat'], cwd=shbuild)
    run([shbuild / 'mksyntax'], cwd=shbuild)
    run(['/bin/sh', SH / 'mkbuiltins', SH], cwd=shbuild)
    run(['/bin/sh', SH / 'mktokens'], cwd=shbuild)
    sources = [SH / (n + '.c') for n in '''alias arith_yacc arith_yylex cd error eval exec expand histedit input jobs mail main memalloc miscbltin mystring options output parser redir show trap var'''.split()]
    sources += [SH / 'bltin/echo.c', ROOT / 'shell_cmds/kill/kill.c', ROOT / 'shell_cmds/test/test.c', ROOT / 'shell_cmds/printf/printf.c']
    sources += [shbuild / (n + '.c') for n in ['builtins', 'nodes', 'syntax']]
    compile_sources(sources, ['-DSHELL', '-DNO_HISTORY', '-I' + str(SH), '-I' + str(shbuild)], shbuild)
    binaries = {
        'launchd': OBJECTS['init'],
        'sh': OBJECTS['shell'],
        'console-probe': OBJECTS['probe'],
        'random-probe': OBJECTS['rngprobe'],
    }
    for name, spec in COMMANDS.items():
        binaries[name] = [str(obj) for obj in compile_sources(
            [ROOT / 'shell_cmds' / source for source in spec['sources']],
            [], BUILD / ('cmd-' + name))]
    for name, objects in binaries.items():
        run(['xcrun', 'ld', '-r', '-arch', 'arm64', '-o', BUILD / (name + '-all.o'), *objects])
    (BUILD / 'objects.json').write_text(json.dumps({'binaries': binaries, 'components': OBJECTS}, indent=2) + '\n')
elif args.stage == 'link':
    system = ROOT / 'build/console-runtime-root/usr/lib/libSystem.B.dylib'
    binaries = json.loads((BUILD / 'objects.json').read_text())['binaries']
    for name, objects in binaries.items():
        run(['xcrun', 'ld', '-arch', 'arm64', '-platform_version', 'macos', release, release,
             '-e', '_main', '-dead_strip', '-syslibroot', ROOT / 'build/console-runtime-root',
             '-o', BUILD / name, *objects, system])

else:
    import shutil
    root = ROOT / 'build/root/console-tree'
    if root.exists():
        shutil.rmtree(root)
    shutil.copytree(ROOT / 'build/console-runtime-root', root)
    for directory in ['sbin', 'bin', 'dev', 'tmp', 'etc', 'var/tmp', 'var/run', 'var/log', 'var/root',
                      'usr/libexec']:
        (root / directory).mkdir(parents=True, exist_ok=True)
    for name, directory in [('launchd', 'sbin'), ('sh', 'bin'), ('console-probe', 'usr/libexec'), ('random-probe', 'usr/libexec')]:
        shutil.copy2(BUILD / name, root / directory / name)
    for name, spec in COMMANDS.items():
        target = root / spec['install']
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(BUILD / name, target)
    (root / 'bin/[').symlink_to('test')
    shutil.copy2(ROOT / 'userspace/shell-commands-test.sh', root / 'usr/libexec/shell-commands-test.sh')
    shutil.copy2(ROOT / 'userspace/rc', root / 'etc/rc')
    (root / 'etc/master.passwd').write_text('root:*:0:0::0:0:System Administrator:/var/root:/bin/sh\n')
    (root / 'etc/master.passwd').chmod(0o600)
    (root / 'etc/passwd').write_text('root:*:0:0:System Administrator:/var/root:/bin/sh\n')
    (root / 'etc/group').write_text('wheel:*:0:root\n')
    (root / 'tmp').chmod(0o1777)
    (root / 'var/tmp').chmod(0o1777)
