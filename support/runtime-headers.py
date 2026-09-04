#!/usr/bin/env python3
"""Project-local private-header layout used by Apple's runtime builds."""
from pathlib import Path

project = Path(__file__).resolve().parent.parent
include = project / "build/runtime-headers/usr/local/include"
headers = {
    "os/atomic.h": "xnu/libkern/os/atomic.h",
    "os/atomic_private.h": "xnu/libkern/os/atomic_private.h",
    "os/atomic_private_impl.h": "xnu/libkern/os/atomic_private_impl.h",
    "os/base_private.h": "xnu/libkern/os/base_private.h",
    "os/alloc_once_private.h": "Libsystem/alloc_once_private.h",
    "os/thread_self_restrict.h": "xnu/libsyscall/os/thread_self_restrict.h",
    "mach/mach.h": "xnu/libsyscall/mach/mach/mach.h",
    "mach/message.h": "xnu/osfmk/mach/message.h",
    "mach/mach_time_private.h": "xnu/osfmk/mach/mach_time_private.h",
    "_libkernel_init.h": "xnu/libsyscall/wrappers/_libkernel_init.h",
    "machine/cpu_capabilities.h": "xnu/osfmk/machine/cpu_capabilities.h",
    "arm/cpu_capabilities.h": "xnu/osfmk/arm/cpu_capabilities.h",
    "mach/vm_reclaim.h": "xnu/osfmk/mach/vm_reclaim.h",
    "mach/vm_reclaim_private.h": "xnu/osfmk/mach/vm_reclaim_private.h",
    "thread_stack_pcs.h": "Libc/gen/thread_stack_pcs.h",
    "corecrypto": "xnu/EXTERNAL_HEADERS/corecrypto",
    "spawn_private.h": "xnu/libsyscall/wrappers/spawn/spawn_private.h",
    "spawn_filtering_private.h": "xnu/libsyscall/wrappers/spawn/spawn_filtering_private.h",
    "System/atexit.h": "Libc/stdlib/FreeBSD/atexit.h",
    "System/sys": "xnu/bsd/sys",
    "System/mach": "xnu/BUILD/obj/EXPORT_HDRS/osfmk/mach",
    "System/machine": "xnu/BUILD/obj/EXPORT_HDRS/osfmk/machine",
    "System/arm": "xnu/BUILD/obj/EXPORT_HDRS/osfmk/arm",
}
for name, source in headers.items():
    target = include / name
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.is_symlink():
        if target.readlink() == project / source:
            continue
        target.unlink()
    target.symlink_to(project / source)
