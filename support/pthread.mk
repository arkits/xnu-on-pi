# Run from the project root after XNU's exporthdrs target.
# Source: apple-oss-distributions/libpthread, tag libpthread-539.100.4.

PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
PTHREAD_SRC ?= $(PROJECT_DIR)/libpthread
PTHREAD_BUILD ?= $(PROJECT_DIR)/build/pthread
XNU_HEADERS ?= $(PROJECT_DIR)/xnu/BUILD/obj/EXPORT_HDRS
KDKROOT ?= /Library/Developer/KDKs/KDK_26.5_25F71.kdk
KERNEL_HEADERS := $(KDKROOT)/System/Library/Frameworks/Kernel.framework
PTHREAD_SDK ?= $(shell xcrun --sdk macosx --show-sdk-path)
SDK_KERNEL_HEADERS := $(PTHREAD_SDK)/System/Library/Frameworks/Kernel.framework
PTHREAD_CC ?= $(shell xcrun --sdk macosx --find clang)
PTHREAD_AR ?= $(shell xcrun --find ar)

PTHREAD_CFLAGS := -arch arm64 -mcpu=cortex-a72 -std=gnu11 -Os -g \
	-isysroot $(PTHREAD_SDK) -nostdinc -fno-builtin -fno-common -mkernel \
	-DXNU_KERNEL_PRIVATE -DMACH_KERNEL_PRIVATE -DABSOLUTETIME_SCALAR_TYPE \
	-DNEEDS_SCHED_CALL_T -D__PTHREAD_EXPOSE_INTERNALS__ \
	-DMACH_ASSERT -DDEVELOPMENT -DKERNEL -DKERNEL_PRIVATE \
	-DDRIVER_PRIVATE -DAPPLE -DNeXT \
	-Wno-conversion -Wno-int-conversion -Wno-sign-conversion \
	-Dpthread_kern=pthread_kec_callbacks \
	-Dcurrent_uthread=pthread_kec_current_uthread \
	-I$(PTHREAD_SRC)/private -I$(PTHREAD_SRC)/include -I$(PTHREAD_SRC) \
	$(foreach component,osfmk bsd iokit libkern pexpert,-isystem $(XNU_HEADERS)/$(component)) \
	-isystem $(KERNEL_HEADERS)/Headers -isystem $(KERNEL_HEADERS)/PrivateHeaders \
	-I$(SDK_KERNEL_HEADERS)/PrivateHeaders -I$(SDK_KERNEL_HEADERS)/Headers

PTHREAD_OBJECTS := $(addprefix $(PTHREAD_BUILD)/,kern_init.o kern_support.o kern_synch.o)

.PHONY: all
all: $(PTHREAD_BUILD)/libpthread_kernel.a

$(PTHREAD_BUILD):
	mkdir -p $@

$(PTHREAD_BUILD)/%.o: $(PTHREAD_SRC)/kern/%.c | $(PTHREAD_BUILD)
	$(PTHREAD_CC) $(PTHREAD_CFLAGS) -MMD -MP -c $< -o $@

$(PTHREAD_BUILD)/libpthread_kernel.a: $(PTHREAD_OBJECTS)
	$(PTHREAD_AR) rcs $@ $^

-include $(PTHREAD_OBJECTS:.o=.d)
