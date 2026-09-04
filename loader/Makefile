SWIFTC ?= swiftc
CLANG ?= clang
LLD ?= ld.lld
OBJCOPY ?= llvm-objcopy
QEMU ?= qemu-system-aarch64

BUILD_DIR := build
DTB := firmware/bcm2711-rpi-4-b.dtb
KERNEL ?= ../xnu/BUILD/obj/DEVELOPMENT_ARM64_BCM2711/kernel.development.bcm2711
ROOT_IMAGE ?= ../build/root/root.hfs
ELF := $(BUILD_DIR)/loader.elf
IMAGE := $(BUILD_DIR)/loader.img

SWIFTFLAGS := \
	-target aarch64-none-none-elf \
	-target-cpu cortex-a72 \
	-enable-experimental-feature Embedded \
	-no-allocations \
	-whole-module-optimization \
	-Osize \
	-parse-as-library \
	-Xfrontend -disable-stack-protector \
	-Xfrontend -function-sections

# Opt-in kernel console gate. Flag changes invalidate Loader.o automatically.
IRQ_TEST ?= 0
ifeq ($(IRQ_TEST),1)
SWIFTFLAGS += -D BCM2711_IRQ_TEST
endif

CLANGFLAGS := \
	--target=aarch64-none-elf \
	-mcpu=cortex-a72 \
	-ffreestanding \
	-fno-stack-protector

LDFLAGS := \
	-T linker.ld \
	--gc-sections \
	--build-id=none \
	-static	

.PHONY: all run verify-dtb FORCE

all: $(IMAGE)

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/flags: FORCE | $(BUILD_DIR)
	@echo '$(SWIFTFLAGS)' > $@.tmp
	@cmp -s $@.tmp $@ || cp $@.tmp $@
	@rm $@.tmp

$(BUILD_DIR)/blob-paths: FORCE | $(BUILD_DIR)
	@printf '%s\n' '$(abspath $(KERNEL))' '$(abspath $(ROOT_IMAGE))' > $@.tmp
	@cmp -s $@.tmp $@ || cp $@.tmp $@
	@rm $@.tmp

$(BUILD_DIR)/Loader.o: Loader.swift $(BUILD_DIR)/flags | $(BUILD_DIR)
	$(SWIFTC) $< $(SWIFTFLAGS) \
		-module-cache-path $(BUILD_DIR)/module-cache \
		-c -o $@

$(BUILD_DIR)/start.o: start.S | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) \
		-c $< -o $@

$(BUILD_DIR)/kernel_blob.o: kernel_blob.S $(KERNEL) $(BUILD_DIR)/blob-paths | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) \
		-DKERNEL_PATH=\"$(abspath $(KERNEL))\" \
		-c $< -o $@

$(BUILD_DIR)/root_blob.o: root_blob.S $(ROOT_IMAGE) $(BUILD_DIR)/blob-paths | $(BUILD_DIR)
	$(CLANG) $(CLANGFLAGS) -DROOT_IMAGE_PATH=\"$(abspath $(ROOT_IMAGE))\" -c $< -o $@

$(ELF): $(BUILD_DIR)/start.o $(BUILD_DIR)/Loader.o $(BUILD_DIR)/kernel_blob.o $(BUILD_DIR)/root_blob.o linker.ld
	$(LLD) $(LDFLAGS) \
		$(BUILD_DIR)/start.o \
		$(BUILD_DIR)/Loader.o \
		$(BUILD_DIR)/kernel_blob.o \
		$(BUILD_DIR)/root_blob.o \
 		-o $@

$(IMAGE): $(ELF)
	$(OBJCOPY) --output-target=binary $< $@

verify-dtb: $(DTB)
	@echo "75761b73c284e26623e4d1624bff13e67bce2ae620880efd81d6571a3739fcfb  $(DTB)" \
		| shasum -a 256 -c -

run: $(IMAGE) verify-dtb
	$(QEMU) \
		-M raspi4b \
		-kernel $(IMAGE) \
		-dtb $(DTB) \
		-display none \
		-serial stdio \
		-monitor none
