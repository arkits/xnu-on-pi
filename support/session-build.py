#!/usr/bin/env python3
"""Build configured source components; host-linked probe binaries are never staged."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build/session'
SDK = '/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk'
FLAGS = f'-Os -mcpu=cortex-a72 -fno-stack-check -mmacosx-version-min=26.4 -isysroot {SDK} -include {ROOT}/support/runtime-compat.h -DTARGET_OS_EXCLAVEKIT=0'
ENV = {**os.environ, 'CC': 'xcrun clang', 'CFLAGS': FLAGS}
BUILD.mkdir(parents=True, exist_ok=True)


def run(args, cwd, log):
    subprocess.run([str(a) for a in args], cwd=cwd, env=ENV,
                   stdout=log, stderr=subprocess.STDOUT, check=True)


def component(name, prepare):
    source = ROOT / name
    digest = hashlib.sha256(Path(__file__).read_bytes())
    for args in [('rev-parse', 'HEAD'), ('diff', 'HEAD')]:
        digest.update(subprocess.check_output(['git', '-C', source, *args]))
    key = digest.hexdigest()
    stamp = BUILD / (name + '.stamp')
    if stamp.exists() and stamp.read_text() == key:
        return
    work = BUILD / name
    if work.exists():
        shutil.rmtree(work)
    work.mkdir()
    with (BUILD / (name + '.log')).open('w') as log:
        prepare(work, log)
    stamp.write_text(key)


def ncurses(work, log):
    run(['/bin/sh', ROOT / 'ncurses/ncurses/configure', '--prefix=/usr',
         '--without-shared', '--without-debug', '--without-ada', '--without-cxx',
         '--without-cxx-binding', '--without-tests', '--without-progs',
         '--disable-db-install', '--enable-widec', '--enable-termcap',
         '--with-terminfo-dirs=/usr/share/terminfo'], work, log)
    run(['make', '-C', 'include'], work, log)
    header = work / 'include/curses.h'
    # Apple's historical ABI aliases are not part of our single source ABI.
    text = header.read_text()
    assert '@@ABIDECLS@@' in text
    header.write_text(text.replace('@@ABIDECLS@@', '/* Standalone: no historical ABI aliases. */'))
    run(['make', '-j8'], work, log)
    run(['/usr/bin/tic', '-x', '-e', 'vt100,vt102,vt220,xterm,xterm-256color,ansi,dumb',
         '-o', work / 'terminfo', ROOT / 'ncurses/ncurses/misc/terminfo.src'], work, log)


def zsh(work, log):
    cpp = f'-I{BUILD}/ncurses/include -idirafter {ROOT}/xnu/BUILD/obj/EXPORT_HDRS/bsd -idirafter {ROOT}/xnu/BUILD/obj/EXPORT_HDRS/osfmk'
    run(['/bin/sh', ROOT / 'zsh/zsh/configure', '--prefix=/usr', '--bindir=/bin',
         '--disable-dynamic', '--disable-gdbm', '--disable-pcre', '--with-tcsetpgrp',
         '--with-term-lib=ncursesw', f'CPPFLAGS={cpp}', f'LDFLAGS=-L{BUILD}/ncurses/lib'], work, log)
    config = work / 'config.h'
    config.write_text(config.read_text().replace('#define HAVE_ICONV 1', '/* No external iconv. */')
                      .replace('#define ICONV_FROM_LIBICONV 1', '/* No external iconv. */'))
    modules = work / 'config.modules'
    wanted = {'zsh/files', 'zsh/stat', 'zsh/datetime', 'zsh/terminfo', 'zsh/termcap', 'zsh/system'}
    lines = []
    for line in modules.read_text().splitlines():
        if any(line.startswith('name=' + n + ' ') for n in wanted):
            line = line.replace('link=no', 'link=static').replace('link=dynamic', 'link=static').replace('auto=yes', 'auto=no')
        lines.append(line)
    modules.write_text('\n'.join(lines) + '\n')
    run(['make', '-j8'], work, log)


def less(work, log):
    run(['/bin/sh', ROOT / 'less/less/configure', '--prefix=/usr', '--with-regex=posix'], work, log)
    run(['make', '-j8'], work, log)


def vim(work, log):
    shutil.copytree(ROOT / 'vim/src', work / 'src')
    source = work / 'src'
    run(['/bin/sh', 'configure', '--prefix=/usr', '--with-features=tiny',
         '--enable-gui=no', '--without-x', '--disable-channel', '--disable-netbeans',
         '--disable-nls', '--disable-gpm', '--disable-sysmouse', '--disable-darwin'], source, log)
    config = source / 'auto/config.h'
    config.write_text(config.read_text().replace('#define HAVE_ICONV 1', '/* No external iconv. */'))
    # Apple's source archive omits xdiff. Tiny Vim does not enable FEAT_DIFF;
    # remove stale generated dependencies on those absent optional sources.
    makefile = source / 'Makefile'
    makefile.write_text(makefile.read_text().split('### Dependencies:')[0])
    run(['make', '-j8', 'XDIFF_INCL=', 'XDIFF_OBJS_USED='], source, log)


for name, prepare in [('ncurses', ncurses), ('zsh', zsh), ('less', less), ('vim', vim)]:
    print('Session component:', name, flush=True)
    component(name, prepare)
