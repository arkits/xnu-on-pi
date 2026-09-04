# Build the matching Apple OSS archives and dyld for the standalone ABI root.
.DEFAULT_GOAL := all
include $(dir $(lastword $(MAKEFILE_LIST)))runtime-version.mk
USER_SDK ?= /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
RUNTIME_FLAGS := -include $(PROJECT_DIR)/support/runtime-compat.h -DXNU_PLATFORM_MacOSX=1 -DTARGET_OS_EXCLAVECORE=0 -DTARGET_OS_EXCLAVEKIT=0 -mcpu=cortex-a72 -fno-stack-check -Wno-error=unused-but-set-variable -Wno-error=undef -Wno-error=gnu-folding-constant \
    -idirafter $(PROJECT_DIR)/libplatform/private \
    -idirafter $(PROJECT_DIR)/libmalloc/private \
    -idirafter $(PROJECT_DIR)/libpthread/private \
    -idirafter $(PROJECT_DIR)/xnu/BUILD/obj/EXPORT_HDRS/osfmk \
    -idirafter $(PROJECT_DIR)/xnu/BUILD/obj/EXPORT_HDRS/bsd \
    -idirafter $(PROJECT_DIR)/xnu/libsyscall \
    -idirafter $(PROJECT_DIR)/xnu/libsyscall/wrappers/libproc \
    -I$(PROJECT_DIR)/xnu/bsd \
    -idirafter $(PROJECT_DIR)/xnu/libkern \
    -idirafter $(PROJECT_DIR)/libclosure \
    -idirafter $(PROJECT_DIR)/dyld/include \
    -idirafter $(PROJECT_DIR)/Libc/darwin \
    -I$(PROJECT_DIR)/build/runtime-headers/usr/include \
    -I$(PROJECT_DIR)/build/runtime-headers/usr/local/include \
    -I$(PROJECT_DIR)/build/runtime-headers/usr/local/include/dyld
XCODE_SETTINGS = SDKROOT=$(USER_SDK) ARCHS=arm64 ONLY_ACTIVE_ARCH=YES LLVM_LTO=NO IS_ZIPPERED=NO BUILD_VARIANTS=normal \
    MACOSX_DEPLOYMENT_TARGET=$(RUNTIME_MACOS) CODE_SIGNING_ALLOWED=NO \
    OBJROOT=$(PROJECT_DIR)/build/$(RUNTIME)-obj \
    SYMROOT=$(PROJECT_DIR)/build/$(RUNTIME)-products \
    DSTROOT=$(PROJECT_DIR)/build/$(RUNTIME)-dst \
    CLANG_MODULE_CACHE_PATH=$(PROJECT_DIR)/build/$(RUNTIME)-module-cache \
    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS)' MTE_DEFINITIONS=CONFIG_MTE=0
.PHONY: dyld libc libsyscall malloc pthread headers dyld-archives libc-full \
    pthread-full libdyld libsyscall-full malloc-full

# Recursive invocations deliberately sequence the layers, including with -j.
# The process libraries and dyld's separate static bootstrap variants are both
# built before linking libSystem's cyclic component interfaces.
.PHONY: all root gate source-check stage-dyld-archives
ABI_STAGE ?= dyld
ifeq ($(abspath $(firstword $(MAKEFILE_LIST))),$(PROJECT_DIR)/support/runtime.mk)
all: source-check
	$(MAKE) -f $(PROJECT_DIR)/support/kernel.mk headers
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk libsyscall-full
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk libsyscall
	$(MAKE) -f $(PROJECT_DIR)/support/platform.mk
	$(MAKE) -f $(PROJECT_DIR)/support/platform.mk PLATFORM_PROFILE=process
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk pthread-full
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk pthread
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk malloc-full
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk libc-full
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk libc
	$(MAKE) -f $(PROJECT_DIR)/support/user-crypto.mk
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk stage-dyld-archives
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk libdyld
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk dyld
	$(MAKE) -f $(PROJECT_DIR)/support/system-runtime.mk
	$(MAKE) -f $(PROJECT_DIR)/support/userland.mk probe-object
	python3 $(PROJECT_DIR)/support/link-runtime.py
	$(MAKE) -f $(PROJECT_DIR)/support/userland.mk dynamic
	python3 $(PROJECT_DIR)/support/audit-runtime.py
	python3 $(PROJECT_DIR)/support/audit-user-instructions.py \
	    $(PROJECT_DIR)/build/runtime-root/usr/lib/dyld \
	    $(PROJECT_DIR)/build/runtime-root/usr/lib/libSystem.B.dylib \
	    $(PROJECT_DIR)/build/runtime-root/usr/lib/system/*.dylib \
	    $(PROJECT_DIR)/build/userland/abi-probe

root: all
	$(MAKE) -f $(PROJECT_DIR)/support/userland.mk dynamic-root

gate: root
	$(MAKE) -C $(PROJECT_DIR)/loader TEST_ENTROPY=1 ABI_TEST=1 ROOT_IMAGE=$(PROJECT_DIR)/build/root/dynamic.hfs all
	python3 $(PROJECT_DIR)/support/abi-test.py --stage $(ABI_STAGE) --log $(PROJECT_DIR)/build/runtime-gate.log
endif

source-check:
	python3 $(PROJECT_DIR)/support/apple-sources.py

# Generic archives retain the normal process/thread initialization paths.
libc-full: RUNTIME = libc-full
libc-full: headers
	xcodebuild -project $(PROJECT_DIR)/Libc/Libc.xcodeproj -target libc_static \
	    -configuration Release $(XCODE_SETTINGS) \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DPRIVATE -DLIBC_NO_LIBTRACE=1 -DLIBC_NO_CORECRYPTO=1 -DLIBC_NO_NOTIFY=1'
	# Xcode does not track this generated archive file list as a link input.
	xcrun libtool -static -arch_only arm64 -o $(PROJECT_DIR)/build/libc-full-products/Release/libc.a \
	    -filelist $(PROJECT_DIR)/build/libc-full-obj/Libc.build/Release/libc_static.build/Objects-normal/arm64/c.LinkFileList \
	    -filelist $(PROJECT_DIR)/build/libc-full-products/Release/normal.linklist.libtool

pthread-full: RUNTIME = pthread-full
pthread-full: headers
	xcodebuild -project $(PROJECT_DIR)/libpthread/libpthread.xcodeproj -target "libpthread generic" \
	    -configuration Release $(XCODE_SETTINGS) RC_ProjectSourceVersion=$(RUNTIME_PTHREAD_VERSION) \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DPRIVATE -DPTHREAD_NO_XBS=1 -DPTHREAD_NO_THREAD_SELF_RESTRICT=1 -D_PTHREAD_CONFIG_JIT_WRITE_PROTECT=0 -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/xnu/libsyscall/mach'

libdyld: RUNTIME = libdyld
libdyld: headers
	xcodebuild -project $(PROJECT_DIR)/dyld/dyld.xcodeproj -target libdyld.dylib \
	    -configuration Release $(XCODE_SETTINGS) RC_ProjectSourceVersion=$(RUNTIME_DYLD_VERSION) \
	    DYLD_ARM64_FEATURES= MACH_O_TYPE=staticlib OTHER_LDFLAGS= \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DDYLD_NO_VPROC=1 -DPRIVATE -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/dyld/mach_o'

libsyscall-full: RUNTIME = libsyscall-full
libsyscall-full: headers
	xcodebuild -project $(PROJECT_DIR)/xnu/libsyscall/Libsyscall.xcodeproj \
	    -target Libsyscall_dynamic -configuration Release $(XCODE_SETTINGS) \
	    RC_ProjectSourceVersion=$(RUNTIME_XNU_VERSION) MACH_O_TYPE=staticlib OTHER_LDFLAGS= \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DPRIVATE -DLIBSYSCALL_STANDALONE=1 -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/xnu/bsd' \
	    OTHER_MIGFLAGS='$$(inherited) -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/xnu/bsd'

malloc-full: RUNTIME = malloc-full
malloc-full: headers
	xcodebuild -project $(PROJECT_DIR)/libmalloc/libmalloc.xcodeproj \
	    -target libsystem_malloc -configuration Release $(XCODE_SETTINGS) \
	    MACH_O_TYPE=staticlib OTHER_LDFLAGS= \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DCONFIG_FEATUREFLAGS_SIMPLE=0 -DCONFIG_NANOZONE=0 -DCONFIG_XZONE_MALLOC=0 -DCONFIG_SANITIZER=0 -DPRIVATE -I$(PROJECT_DIR)/xnu/osfmk'

headers: source-check
	$(MAKE) -C $(PROJECT_DIR)/AvailabilityVersions install \
	    OBJROOT=$(PROJECT_DIR)/build/availability-obj \
	    SYMROOT=$(PROJECT_DIR)/build/availability-sym \
	    DSTROOT=$(PROJECT_DIR)/build/runtime-headers
	python3 $(PROJECT_DIR)/support/runtime-headers.py

dyld: RUNTIME = dyld
dyld: headers
	xcodebuild -project $(PROJECT_DIR)/dyld/dyld.xcodeproj -target dyld \
	    -configuration Release $(XCODE_SETTINGS) RC_ProjectSourceVersion=$(RUNTIME_DYLD_VERSION) \
	    DYLD_ARM64_FEATURES= RUNTIME_DYLD_ARCHIVE_DIR=$(PROJECT_DIR)/build/dyld-libs \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DDYLD_NO_AMFI=1 -DDYLD_NO_SANDBOX=1 -DDYLD_USE_BEARSSL=1 -I$(PROJECT_DIR)/bearssl/inc -DPRIVATE -I$(PROJECT_DIR)/xnu/osfmk'

dyld-archives:
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk libsyscall
	$(MAKE) -f $(PROJECT_DIR)/support/platform.mk
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk pthread
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk libc
	$(MAKE) -f $(PROJECT_DIR)/support/user-crypto.mk
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk stage-dyld-archives

stage-dyld-archives:
	mkdir -p $(PROJECT_DIR)/build/dyld-libs
	ln -sf ../libc-products/Release/libc_dyld.a $(PROJECT_DIR)/build/dyld-libs/libc.a
	ln -sf ../libsyscall-products/Release/libsystem_kernel.a $(PROJECT_DIR)/build/dyld-libs/libkernel.a
	ln -sf ../pthread-products/Release/libpthread_dyld.a $(PROJECT_DIR)/build/dyld-libs/libpthread.a
	ln -sf ../platform/libplatform_dyld.a $(PROJECT_DIR)/build/dyld-libs/libplatform.a
	ln -sf ../user-crypto/libdigest.a $(PROJECT_DIR)/build/dyld-libs/libdigest.a
libc: RUNTIME = libc
libc: headers
	xcodebuild -project $(PROJECT_DIR)/Libc/Libc.xcodeproj -target Libc_dyld \
	    -configuration Release $(XCODE_SETTINGS)

libsyscall: RUNTIME = libsyscall
libsyscall: headers
	xcodebuild -project $(PROJECT_DIR)/xnu/libsyscall/Libsyscall.xcodeproj \
	    -target Libsyscall_static -configuration Release $(XCODE_SETTINGS) \
	    RC_ProjectSourceVersion=$(RUNTIME_XNU_VERSION) \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DPRIVATE -DLIBSYSCALL_STANDALONE=1 -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/xnu/bsd' \
	    OTHER_MIGFLAGS='$$(inherited) -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/xnu/bsd'

# The published libmalloc_static target omits required VM/rack/config objects.
malloc: malloc-full

pthread: RUNTIME = pthread
pthread: headers
	xcodebuild -project $(PROJECT_DIR)/libpthread/libpthread.xcodeproj \
	    -target "libpthread dyld" -configuration Release $(XCODE_SETTINGS) \
	    OTHER_CFLAGS='$$(inherited) $(RUNTIME_FLAGS) -DPRIVATE -DPTHREAD_NO_THREAD_SELF_RESTRICT=1 -D_PTHREAD_CONFIG_JIT_WRITE_PROTECT=0 -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/xnu/libsyscall/mach'
