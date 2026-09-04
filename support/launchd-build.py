#!/usr/bin/env python3
"""Build the historical Apple launchd port and release-matched console shell."""
import argparse
import json
from pathlib import Path
import subprocess

OBJECTS = {}

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build/launchd'
SDK = Path('/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
SRC = ROOT / 'launchd/launchd/src'
SH = ROOT / 'shell_cmds/sh'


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
    mig = BUILD / 'mig'
    mig.mkdir(exist_ok=True)
    for name in ['protocol_vproc', 'protocol_job_reply', 'launchd_internal', 'notify', 'exc']:
        source = SRC / (name + '.defs') if name not in ['notify', 'exc'] else ROOT / 'xnu/osfmk/mach' / (name + '.defs')
        run(['xcrun', 'mig', '-arch', 'arm64', '-isysroot', SDK,
             '-I' + str(SRC), '-I' + str(ROOT / 'xnu/osfmk'),
             '-header', name + '.h', '-sheader', name + 'Server.h',
             '-user', name + 'User.c', '-server', name + 'Server.c', source], cwd=mig)
    compile_sources([ROOT / 'Libsystem/standalone_fenv.c'], [], BUILD / 'extra')
    info = ROOT / 'Libinfo/lookup.subproj'
    compile_sources([info / (n + '.c') for n in ['file_module', 'si_data', 'ils', 'thread_data', 'standalone']] + [ROOT / 'Libinfo/gen.subproj/getifaddrs.c'],
                    ['-I' + str(info), '-I' + str(ROOT / 'Libinfo/Libinfo')], BUILD / 'info')
    flags = ['-I' + str(SRC), '-I' + str(mig), '-include', 'spawn.h',
             '-include', str(ROOT / 'xnu/libsyscall/wrappers/spawn/spawn_private.h')]
    daemon = ['launchd', 'launchd_core_logic', 'launchd_runtime', 'launchd_unix_ipc', 'launchd_runtime_kill']
    generated = ['protocol_vprocServer', 'protocol_job_replyUser', 'launchd_internalUser',
                 'launchd_internalServer', 'notifyServer', 'excServer']
    compile_sources([SRC / (n + '.c') for n in daemon] + [mig / (n + '.c') for n in generated], flags, BUILD / 'daemon')
    compile_sources([SRC / (n + '.c') for n in ['liblaunch', 'libbootstrap', 'libvproc']] +
                    [mig / 'protocol_vprocUser.c'], flags, BUILD / 'liblaunch')
    expat = ROOT / 'expat/expat/lib'
    compile_sources([expat / (n + '.c') for n in ['xmlparse', 'xmlrole', 'xmltok']],
                    ['-I' + str(ROOT / 'expat'), '-I' + str(expat), '-DHAVE_EXPAT_CONFIG_H'], BUILD / 'xml')
    compile_sources([SRC / 'launchctl_standalone.c'], flags + ['-I' + str(expat), '-I' + str(ROOT / 'hfs/core'), '-Wall', '-Wextra', '-Werror'], BUILD / 'client')
    compile_sources([ROOT / 'userspace/console-probe.c'], flags + ['-Wall', '-Wextra', '-Werror'], BUILD / 'probe')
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
        'launchd': OBJECTS['daemon'] + OBJECTS['liblaunch'],
        'launchctl': OBJECTS['client'] + OBJECTS['liblaunch'] + OBJECTS['xml'],
        'sh': OBJECTS['shell'],
        'console-probe': OBJECTS['probe'] + OBJECTS['liblaunch'],
    }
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
                      'usr/libexec', 'System/Library/LaunchDaemons']:
        (root / directory).mkdir(parents=True, exist_ok=True)
    for name, directory in [('launchd', 'sbin'), ('launchctl', 'bin'), ('sh', 'bin'), ('console-probe', 'usr/libexec')]:
        shutil.copy2(BUILD / name, root / directory / name)
    shutil.copy2(ROOT / 'userspace/LaunchDaemons/org.xnu-on-pi.console.plist', root / 'System/Library/LaunchDaemons')
    (root / 'etc/master.passwd').write_text('root:*:0:0::0:0:System Administrator:/var/root:/bin/sh\n')
    (root / 'etc/master.passwd').chmod(0o600)
    (root / 'etc/passwd').write_text('root:*:0:0:System Administrator:/var/root:/bin/sh\n')
    (root / 'etc/group').write_text('wheel:*:0:root\n')
    (root / 'tmp').chmod(0o1777)
    (root / 'var/tmp').chmod(0o1777)
