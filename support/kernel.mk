# Reproduce a standalone Broadcom kernel build from the project root.
PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
BOARD ?= BCM2711
KDKROOT ?= /Library/Developer/KDKs/KDK_26.5_25F71.kdk
CLANG := $(shell xcrun --find clang)
WARNINGS := -Wno-missing-include-dirs -Wno-reserved-identifier -Wno-unused-but-set-variable -Wno-pointer-to-int-cast -Wno-void-pointer-to-int-cast -Wno-implicit-int-float-conversion -Wno-gnu-folding-constant
ARCHIVES := $(PROJECT_DIR)/libdispatch/dst-a72/usr/local/lib/kernel/libfirehose_kernel.a $(PROJECT_DIR)/build/pthread/libpthread_kernel.a $(PROJECT_DIR)/build/bearssl/libbearssl_kernel.a $(PROJECT_DIR)/build/hfs/libhfs_kernel.a
.PHONY: all headers
all headers:
	$(MAKE) -C $(PROJECT_DIR)/xnu $(if $(filter headers,$@),exporthdrs,build) SDKROOT=macosx KDKROOT=$(KDKROOT) \
	    TARGET_CONFIGS='DEVELOPMENT ARM64 $(BOARD)' \
	    BUILD_LTO=0 BUILD_DSYM=0 DO_CTFMERGE=0 MAKEJOBS=-j8 \
	    SYSCTL_HW_PHYSICALCPU=8 SYSCTL_HW_LOGICALCPU=8 MEMORY_SIZE=17179869184 \
	    HOST_CC='$(CLANG) -I$(PROJECT_DIR)/AvailabilityVersions/obj' \
	    OTHER_CFLAGS='$(WARNINGS)' OTHER_CXXFLAGS='$(WARNINGS)' \
	    LD_KERNEL_ARCHIVES='$(ARCHIVES)'
