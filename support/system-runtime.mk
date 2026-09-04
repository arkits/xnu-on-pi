# Compose the first process runtime from source archives. This is the ABI root,
# not the complete macOS libSystem service/dependency set.
.DEFAULT_GOAL := all
include $(dir $(lastword $(MAKEFILE_LIST)))runtime.mk
SYSTEM_BUILD := $(PROJECT_DIR)/build/system-runtime
SYSTEM_FLAGS := -target arm64-apple-macos$(RUNTIME_MACOS) -isysroot $(USER_SDK) $(RUNTIME_FLAGS) \
    -DPRIVATE -D_FORTIFY_SOURCE=0 -Os -g -fno-stack-protector -fno-builtin \
    -I$(PROJECT_DIR)/xnu/osfmk -I$(PROJECT_DIR)/libpthread/include \
    -I$(PROJECT_DIR)/libplatform/include -I$(PROJECT_DIR)/libmalloc/include
.PHONY: all
all: $(SYSTEM_BUILD)/init.o $(SYSTEM_BUILD)/libblocks.a $(SYSTEM_BUILD)/stdio_init.o
$(SYSTEM_BUILD):
	mkdir -p $@
$(SYSTEM_BUILD)/init.o: $(PROJECT_DIR)/Libsystem/abi_probe_init.c $(PROJECT_DIR)/support/system-runtime.mk $(RUNTIME_VERSION_INPUTS) | $(SYSTEM_BUILD)
	xcrun clang $(SYSTEM_FLAGS) -std=gnu11 -Wall -Wextra -Werror -c $< -o $@
$(SYSTEM_BUILD)/stdio_init.o: $(PROJECT_DIR)/Libc/stdio/stdio_init.c $(PROJECT_DIR)/support/system-runtime.mk $(RUNTIME_VERSION_INPUTS) | $(SYSTEM_BUILD)
	xcrun clang $(SYSTEM_FLAGS) -std=gnu11 -c $< -o $@
$(SYSTEM_BUILD)/blocks-%.o: $(PROJECT_DIR)/libclosure/%.cpp $(PROJECT_DIR)/support/system-runtime.mk $(RUNTIME_VERSION_INPUTS) | $(SYSTEM_BUILD)
	xcrun clang++ $(SYSTEM_FLAGS) -std=c++17 -fblocks -fno-exceptions -fno-rtti \
	    -DHAVE_OBJC=0 -DHAVE_UNWIND=0 -c $< -o $@
$(SYSTEM_BUILD)/blocks-%.o: $(PROJECT_DIR)/libclosure/%.c $(PROJECT_DIR)/support/system-runtime.mk $(RUNTIME_VERSION_INPUTS) | $(SYSTEM_BUILD)
	xcrun clang $(SYSTEM_FLAGS) -std=gnu11 -fblocks -DHAVE_OBJC=0 -DHAVE_UNWIND=0 -c $< -o $@
$(SYSTEM_BUILD)/libblocks.a: $(SYSTEM_BUILD)/blocks-runtime.o $(SYSTEM_BUILD)/blocks-data.o $(SYSTEM_BUILD)/blocks-generic_helpers.o
	xcrun ar rcs $@ $^
