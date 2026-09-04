# Static HFS+ component; run after XNU exporthdrs.
PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
HFS_SRC ?= $(PROJECT_DIR)/hfs
HFS_BUILD ?= $(PROJECT_DIR)/build/hfs
XNU_HEADERS ?= $(PROJECT_DIR)/xnu/BUILD/obj/EXPORT_HDRS
KDKROOT ?= /Library/Developer/KDKs/KDK_26.5_25F71.kdk
KERNEL_HEADERS := $(KDKROOT)/System/Library/Frameworks/Kernel.framework
SDK := $(shell xcrun --sdk macosx --show-sdk-path)
CC := $(shell xcrun --find clang)
AR := $(shell xcrun --find ar)
CFLAGS := -arch arm64 -mcpu=cortex-a72 -Os -g -isysroot $(SDK) \
    -nostdinc -fno-builtin -fno-common -mkernel -DKERNEL -DKERNEL_PRIVATE \
    -DDRIVER_PRIVATE -DPRIVATE -DARM64_BOARD_CONFIG_BCM2711 -DCONFIG_HFS_STATIC=1 -DHFS_COMPRESSION=0 -DFIFO=0 \
    -DQUOTA=0 -DNAMEDSTREAMS=0 -DCONFIG_HFS_DIRLINK=0 -DCONFIG_SEARCHFS=0 \
    -DCONFIG_PROTECT=0 -UTARGET_OS_OSX -DTARGET_OS_OSX=0 -DTARGET_OS_IPHONE=0 \
    -Wno-conversion -Wno-deprecated-declarations -Wno-incompatible-pointer-types \
    -I$(HFS_SRC)/core \
    $(foreach component,bsd osfmk iokit libkern pexpert,-isystem $(XNU_HEADERS)/$(component)) \
    -isystem $(KERNEL_HEADERS)/Headers -isystem $(KERNEL_HEADERS)/PrivateHeaders \
    -isystem $(SDK)/System/Library/Frameworks/Kernel.framework/Headers \
    -isystem $(SDK)/System/Library/Frameworks/Kernel.framework/PrivateHeaders
SOURCES := $(wildcard $(HFS_SRC)/core/*.c) $(wildcard $(HFS_SRC)/hfs_encodings/*.c)
OBJECTS := $(patsubst $(HFS_SRC)/%.c,$(HFS_BUILD)/%.o,$(SOURCES)) $(HFS_BUILD)/core/hfs_iokit.o
.PHONY: all
all: $(HFS_BUILD)/libhfs_kernel.a
$(HFS_BUILD)/hfs_encodings/%.o: CFLAGS += -Dhfs_allocated=hfs_encodings_allocated
$(HFS_BUILD)/%.o: $(HFS_SRC)/%.c $(PROJECT_DIR)/support/hfs.mk
	mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -std=gnu11 -MMD -MP -c $< -o $@
$(HFS_BUILD)/%.o: $(HFS_SRC)/%.cpp $(PROJECT_DIR)/support/hfs.mk
	mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -DXNU_KERNEL_PRIVATE -DXNU_PLATFORM_Darwin -std=gnu++17 -fno-exceptions -fno-rtti -MMD -MP -c $< -o $@
$(HFS_BUILD)/libhfs_kernel.a: $(OBJECTS)
	$(AR) rcs $@ $^
-include $(OBJECTS:.o=.d)
