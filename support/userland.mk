include $(dir $(lastword $(MAKEFILE_LIST)))runtime-version.mk
USER_BUILD ?= $(PROJECT_DIR)/build/userland
CC := $(shell xcrun --find clang)
LD := $(shell xcrun --find ld)
USER_SDK ?= /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
RUNTIME_ROOT ?= $(PROJECT_DIR)/build/runtime-root
.PHONY: all probe-object dynamic static-root dynamic-root
all: $(USER_BUILD)/static-probe
$(USER_BUILD):
	mkdir -p $@
$(USER_BUILD)/static.o: $(PROJECT_DIR)/userspace/static.S | $(USER_BUILD)
	$(CC) -target arm64-apple-macos11 -mcpu=cortex-a72 -c $< -o $@
$(USER_BUILD)/static-probe: $(USER_BUILD)/static.o
	$(LD) -arch arm64 -static -e _start -platform_version macos 11.0 11.0 -o $@ $<

$(USER_BUILD)/static-launch.o: $(PROJECT_DIR)/userspace/static.S | $(USER_BUILD)
	$(CC) -target arm64-apple-macos11 -mcpu=cortex-a72 -DPROBE_DYNAMIC=1 -c $< -o $@
$(USER_BUILD)/static-launch: $(USER_BUILD)/static-launch.o
	$(LD) -arch arm64 -static -e _start -platform_version macos 11.0 11.0 -o $@ $<

probe-object: $(USER_BUILD)/abi-probe.o
$(USER_BUILD)/abi-probe.o: $(PROJECT_DIR)/userspace/abi-probe.c $(PROJECT_DIR)/support/userland.mk $(RUNTIME_VERSION_INPUTS) | $(USER_BUILD)
	$(CC) -target arm64-apple-macos$(RUNTIME_MACOS) -mcpu=cortex-a72 -isysroot $(USER_SDK) \
	    -include $(PROJECT_DIR)/support/runtime-compat.h -I$(PROJECT_DIR)/dyld/include \
	    -I$(PROJECT_DIR)/build/runtime-headers/usr/include \
	    -DTARGET_OS_EXCLAVEKIT=0 -DTARGET_OS_EXCLAVECORE=0 \
	    -idirafter $(PROJECT_DIR)/xnu/libsyscall -std=c11 -fblocks -Wall -Wextra -Werror -O2 -c $< -o $@

# Link only against the source-built runtime. Missing artifacts are a hard error.
dynamic: $(USER_BUILD)/abi-probe
$(USER_BUILD)/abi-probe: $(USER_BUILD)/abi-probe.o $(RUNTIME_ROOT)/usr/lib/libSystem.B.dylib $(RUNTIME_ROOT)/usr/lib/dyld $(RUNTIME_VERSION_INPUTS)
	$(LD) -arch arm64 -platform_version macos $(RUNTIME_MACOS) $(RUNTIME_MACOS) -e _main \
	    -syslibroot $(RUNTIME_ROOT) -o $@ $< $(RUNTIME_ROOT)/usr/lib/libSystem.B.dylib

static-root: $(USER_BUILD)/static-probe
	mkdir -p $(PROJECT_DIR)/build/root/tree/sbin $(PROJECT_DIR)/build/root/tree/dev $(PROJECT_DIR)/build/root/tree/tmp
	cp $(USER_BUILD)/static-probe $(PROJECT_DIR)/build/root/tree/sbin/launchd
	python3 $(PROJECT_DIR)/support/root-image.py

dynamic-root: $(USER_BUILD)/static-launch $(USER_BUILD)/abi-probe
	python3 $(PROJECT_DIR)/support/audit-runtime.py --root $(RUNTIME_ROOT) --probe $(USER_BUILD)/abi-probe
	rm -rf $(PROJECT_DIR)/build/root/dynamic-tree
	mkdir -p $(PROJECT_DIR)/build/root/dynamic-tree/sbin $(PROJECT_DIR)/build/root/dynamic-tree/dev $(PROJECT_DIR)/build/root/dynamic-tree/tmp $(PROJECT_DIR)/build/root/dynamic-tree/usr/libexec
	cp -R $(RUNTIME_ROOT)/. $(PROJECT_DIR)/build/root/dynamic-tree/
	cp $(USER_BUILD)/static-launch $(PROJECT_DIR)/build/root/dynamic-tree/sbin/launchd
	cp $(USER_BUILD)/abi-probe $(PROJECT_DIR)/build/root/dynamic-tree/usr/libexec/
	python3 $(PROJECT_DIR)/support/audit-runtime.py --root $(PROJECT_DIR)/build/root/dynamic-tree \
	    --probe $(PROJECT_DIR)/build/root/dynamic-tree/usr/libexec/abi-probe
	python3 $(PROJECT_DIR)/support/root-image.py --tree $(PROJECT_DIR)/build/root/dynamic-tree \
	    --output $(PROJECT_DIR)/build/root/dynamic.hfs --size 16m
