SWIFTC ?= swiftc
CLANG ?= clang
LLD ?= ld.lld
OBJCOPY ?= llvm-objcopy
QEMU ?= qemu-system-aarch64

# The historical Pi 4 output path remains compatible with support/*-test.py.
BOARD ?= bcm2711
ifeq ($(BOARD),bcm2711)
CPU := cortex-a72
DIAGNOSTIC ?= 0
DTB ?= firmware/bcm2711-rpi-4-b.dtb
ifeq ($(DIAGNOSTIC),0)
BUILD_DIR ?= build
endif
else ifeq ($(BOARD),bcm2712)
CPU := cortex-a76
DIAGNOSTIC ?= 1
DTB ?= firmware/bcm2712-rpi-5-b.dtb
else
$(error BOARD must be bcm2711 or bcm2712)
endif
ifeq ($(filter $(DIAGNOSTIC),0 1),)
$(error DIAGNOSTIC must be 0 or 1)
endif
BUILD_DIR ?= build/$(BOARD)/$(if $(filter 1,$(DIAGNOSTIC)),diagnostic,xnu)
BOARD_UPPER := $(shell echo $(BOARD) | tr a-z A-Z)
KERNEL ?= ../xnu/BUILD/obj/DEVELOPMENT_ARM64_$(BOARD_UPPER)/kernel.development.$(BOARD)
ROOT_IMAGE ?= ../build/root/root.hfs
ELF := $(BUILD_DIR)/loader.elf
IMAGE := $(BUILD_DIR)/loader.img
OVERLAYS ?= $(dir $(DTB))overlays

SWIFTFLAGS := \
	-target aarch64-none-none-elf \
	-target-cpu $(CPU) \
	-enable-experimental-feature Embedded \
	-no-allocations \
	-whole-module-optimization \
	-Osize \
	-parse-as-library \
	-Xfrontend -disable-stack-protector \
	-Xfrontend -function-sections

SWIFTFLAGS += -D $(BOARD_UPPER)
ifeq ($(DIAGNOSTIC),1)
SWIFTFLAGS += -D LOADER_DIAGNOSTIC
endif

# Explicit QEMU fixture; never available in Pi 5 images.
TEST_ENTROPY ?= 0
ifeq ($(TEST_ENTROPY),1)
ifneq ($(BOARD),bcm2711)
$(error TEST_ENTROPY is restricted to the Pi 4 QEMU fixture)
endif
SWIFTFLAGS += -D TEST_ENTROPY
endif

# Keep the firmware spin loops intact but publish only CPU 0 to XNU.
PI4_SINGLE_CORE ?= 0
ifeq ($(PI4_SINGLE_CORE),1)
ifneq ($(BOARD),bcm2711)
$(error PI4_SINGLE_CORE requires BOARD=bcm2711)
endif
SWIFTFLAGS += -D PI4_SINGLE_CORE
endif

# Opt-in kernel console gate. Flag changes invalidate Loader.o automatically.
IRQ_TEST ?= 0
ABI_TEST ?= 0
ifeq ($(ABI_TEST),1)
SWIFTFLAGS += -D ABI_TEST
endif
ifeq ($(IRQ_TEST),1)
ifneq ($(BOARD),bcm2711)
$(error IRQ_TEST is currently only supported on bcm2711)
endif
SWIFTFLAGS += -D BCM2711_IRQ_TEST
endif

CLANGFLAGS := \
	--target=aarch64-none-elf \
	-mcpu=$(CPU) \
	-ffreestanding \
	-fno-stack-protector \
	-D$(BOARD_UPPER)=1

LDFLAGS := \
	-T linker.ld \
	--gc-sections \
	--build-id=none \
	-static	

PAYLOAD_OBJECTS :=
ifeq ($(DIAGNOSTIC),0)
PAYLOAD_OBJECTS += $(BUILD_DIR)/kernel_blob.o $(BUILD_DIR)/root_blob.o
endif

.PHONY: all run verify-dtb sdcard FORCE

all: $(IMAGE)

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/flags: FORCE | $(BUILD_DIR)
	@printf '%s\n' '$(SWIFTFLAGS)' '$(CLANGFLAGS)' '$(LDFLAGS)' '$(SWIFTC)' '$(CLANG)' > $@.tmp
	@cmp -s $@.tmp $@ || cp $@.tmp $@
	@rm $@.tmp

$(BUILD_DIR)/blob-paths: FORCE | $(BUILD_DIR)
	@printf '%s\n' '$(abspath $(KERNEL))' '$(abspath $(ROOT_IMAGE))' > $@.tmp
	@cmp -s $@.tmp $@ || cp $@.tmp $@
	@rm $@.tmp

$(BUILD_DIR)/Loader.o: Loader.swift Firmware.swift $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(SWIFTC) Loader.swift Firmware.swift $(SWIFTFLAGS) \
		-module-cache-path $(BUILD_DIR)/module-cache \
		-c -o $@

$(BUILD_DIR)/Entropy.o: Entropy.c ../xnu/pexpert/pexpert/arm64/bcm_rng200.h $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) -Os -I../xnu/pexpert/pexpert -c $< -o $@

# Root device: md0 (embedded RAM disk) or sd0 (SD card, bcm_sdhci driver).
ROOTDEV ?= md0
BOOTARGS ?=
$(BUILD_DIR)/BootArgs.o: BootArgs.c FORCE | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) -Os -DLOADER_EXTRA_BOOTARGS='"rd=$(ROOTDEV) $(BOOTARGS)"' -c $< -o $@

# Device identity (tools/mkidentity-tv.py output); empty: none.
IDENTITY ?=
$(BUILD_DIR)/Identity.o: Identity.c $(IDENTITY) FORCE | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) -Os $(if $(IDENTITY),-DLOADER_IDENTITY_H='"$(abspath $(IDENTITY))"') -c $< -o $@

$(BUILD_DIR)/Framebuffer.o: Framebuffer.c $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) -Os -c $< -o $@

$(BUILD_DIR)/Timebase.o: Timebase.c $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) -Os -c $< -o $@

$(BUILD_DIR)/start.o: start.S $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) \
		-c $< -o $@

$(BUILD_DIR)/kernel_blob.o: kernel_blob.S $(KERNEL) $(BUILD_DIR)/blob-paths $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) \
		-DKERNEL_PATH=\"$(abspath $(KERNEL))\" \
		-c $< -o $@

$(BUILD_DIR)/root_blob.o: root_blob.S $(ROOT_IMAGE) $(BUILD_DIR)/blob-paths $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) -DROOT_IMAGE_PATH=\"$(abspath $(ROOT_IMAGE))\" -c $< -o $@

$(ELF): $(BUILD_DIR)/Entropy.o $(BUILD_DIR)/BootArgs.o $(BUILD_DIR)/Framebuffer.o $(BUILD_DIR)/Timebase.o $(BUILD_DIR)/Identity.o $(BUILD_DIR)/start.o $(BUILD_DIR)/Loader.o $(PAYLOAD_OBJECTS) linker.ld $(BUILD_DIR)/flags
	$(LLD) $(LDFLAGS) \
		$(BUILD_DIR)/start.o \
		$(BUILD_DIR)/Loader.o $(BUILD_DIR)/Entropy.o $(BUILD_DIR)/BootArgs.o $(BUILD_DIR)/Framebuffer.o $(BUILD_DIR)/Timebase.o $(BUILD_DIR)/Identity.o \
		$(PAYLOAD_OBJECTS) \
 		-o $@

$(IMAGE): $(ELF)
	$(OBJCOPY) --output-target=binary $< $@

verify-dtb: $(DTB)
	@echo "75761b73c284e26623e4d1624bff13e67bce2ae620880efd81d6571a3739fcfb  $(DTB)" \
		| shasum -a 256 -c -

ifeq ($(BOARD),bcm2711)
run: $(IMAGE) verify-dtb
	$(QEMU) \
		-M raspi4b \
		-kernel $(IMAGE) \
		-dtb $(DTB) \
		-display none \
		-serial stdio \
		-monitor none

else
run:
	$(error QEMU raspi4b cannot emulate BCM2712; use the sdcard target)
endif

ifeq ($(BOARD),bcm2712)
sdcard: $(IMAGE) $(DTB) $(OVERLAYS)/bcm2712d0.dtbo $(OVERLAYS)/overlay_map.dtb
	python3 sdimage.py --loader $(IMAGE) --dtb $(DTB) --overlays $(OVERLAYS) --output $(BUILD_DIR)/sdcard.img
else
sdcard:
	$(error sdcard currently targets real Pi 5 hardware only)
endif
