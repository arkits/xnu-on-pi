/* macOS 26.4 source-build compatibility with its published header generator. */
#include <Availability.h>
#include <TargetConditionals.h>

/* The published availability DSL stops before this libc compatibility gate. */
#ifndef DYLD_MACOSX_VERSION_15_4
#define DYLD_MACOSX_VERSION_15_4 0x000f0400
#endif

/* Some cohort headers retain the old name for the same platform. */
#ifndef __API_AVAILABLE_PLATFORM_xros
#define __API_AVAILABLE_PLATFORM_xros(v) __API_AVAILABLE_PLATFORM_visionos(v)
#define __API_DEPRECATED_PLATFORM_xros(a, b) __API_DEPRECATED_PLATFORM_visionos(a, b)
#define __API_OBSOLETED_PLATFORM_xros(a, b, c) __API_OBSOLETED_PLATFORM_visionos(a, b, c)
#define __API_UNAVAILABLE_PLATFORM_xros __API_UNAVAILABLE_PLATFORM_visionos
#endif

/* dyld.h uses this annotation without defining it in the OSS release. */
#ifndef DYLD_EXCLAVEKIT_UNAVAILABLE
#if TARGET_OS_EXCLAVEKIT
#define DYLD_EXCLAVEKIT_UNAVAILABLE __attribute__((unavailable))
#else
#define DYLD_EXCLAVEKIT_UNAVAILABLE
#endif
#endif
