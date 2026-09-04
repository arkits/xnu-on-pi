# The published libplatform cohort contains no Xcode project. Build its static
# dyld primitives directly, using generic strings and Cortex-A72 atomics.
.DEFAULT_GOAL := all
include $(dir $(lastword $(MAKEFILE_LIST)))runtime.mk
PLATFORM_PROFILE ?= dyld
PLATFORM_BUILD := $(PROJECT_DIR)/build/platform$(if $(filter process,$(PLATFORM_PROFILE)),-process)
PLATFORM_SRC := $(PROJECT_DIR)/libplatform
PLATFORM_CC := $(shell xcrun --find clang)
PLATFORM_AR := $(shell xcrun --find ar)
PLATFORM_CFLAGS = -target arm64-apple-macos$(RUNTIME_MACOS) -isysroot $(USER_SDK) \
    $(RUNTIME_FLAGS) -std=gnu11 -Os -g -fno-builtin -fno-stack-protector \
    -DPRIVATE $(PLATFORM_VARIANT_FLAGS) -DVARIANT_NO_RESOLVERS=1 \
    -DCONFIG_MTE=0 -DOSATOMIC_USE_INLINED=0 -DOSATOMIC_DEPRECATED=0 \
    -DOSSPINLOCK_USE_INLINED=0 -DOS_UNFAIR_LOCK_INLINE=0 \
    -I$(PROJECT_DIR)/xnu/osfmk -I$(PLATFORM_SRC)/include -I$(PLATFORM_SRC)/internal \
    -I$(PROJECT_DIR)/libpthread/include \
    -I$(PLATFORM_SRC)/src/os/resolver
PLATFORM_C_SOURCES := $(wildcard $(PLATFORM_SRC)/src/string/generic/*.c) \
    $(PLATFORM_SRC)/src/simple/string_io.c $(PLATFORM_SRC)/src/simple/getenv.c \
    $(PLATFORM_SRC)/src/os/alloc_once.c $(PLATFORM_SRC)/src/os/lock.c \
    $(PLATFORM_SRC)/src/os/atomic.c $(PLATFORM_SRC)/src/os/semaphore.c \
    $(PLATFORM_SRC)/src/atomics/arm64/OSAtomic.c
PLATFORM_VARIANT_FLAGS := -DVARIANT_STATIC=1 -DVARIANT_DYLD=1
PLATFORM_ARCHIVE := libplatform_dyld.a
ifeq ($(PLATFORM_PROFILE),process)
PLATFORM_VARIANT_FLAGS := -DVARIANT_STATIC=0 -DLIBPLATFORM_STANDALONE=1 -DPLATFORM_EXPORT_MEMSET=1 -DPLATFORM_EXPORT_FLS=1
PLATFORM_ARCHIVE := libplatform.a
PLATFORM_C_SOURCES += $(PLATFORM_SRC)/src/init.c $(PLATFORM_SRC)/src/atomics/init.c \
    $(PLATFORM_SRC)/src/os/security_config.c $(PLATFORM_SRC)/src/os/script_config.c \
    $(PLATFORM_SRC)/src/simple/asl.c $(PLATFORM_SRC)/src/simple/log_simple.c \
    $(wildcard $(PLATFORM_SRC)/src/setjmp/generic/*.c)
PLATFORM_ASM_SOURCES := $(PLATFORM_SRC)/src/setjmp/arm64/setjmp.s \
    $(PLATFORM_SRC)/src/cachecontrol/arm64/cache.s
endif
PLATFORM_OBJECTS := $(patsubst $(PLATFORM_SRC)/src/%.c,$(PLATFORM_BUILD)/%.o,$(PLATFORM_C_SOURCES))
PLATFORM_OBJECTS += $(patsubst $(PLATFORM_SRC)/src/%.s,$(PLATFORM_BUILD)/%.o,$(PLATFORM_ASM_SOURCES))
.PHONY: all
all: $(PLATFORM_BUILD)/$(PLATFORM_ARCHIVE)
$(PLATFORM_BUILD)/%.o: $(PLATFORM_SRC)/src/%.c $(PROJECT_DIR)/support/platform.mk $(PROJECT_DIR)/support/runtime.mk $(RUNTIME_VERSION_INPUTS) | headers
	mkdir -p $(dir $@)
	$(PLATFORM_CC) $(PLATFORM_CFLAGS) -MMD -MP -c $< -o $@
$(PLATFORM_BUILD)/%.o: $(PLATFORM_SRC)/src/%.s $(PROJECT_DIR)/support/platform.mk $(PROJECT_DIR)/support/runtime.mk $(RUNTIME_VERSION_INPUTS) | headers
	mkdir -p $(dir $@)
	$(PLATFORM_CC) $(PLATFORM_CFLAGS) -x assembler-with-cpp -MMD -MP -c $< -o $@
$(PLATFORM_BUILD)/$(PLATFORM_ARCHIVE): $(PLATFORM_OBJECTS)
	$(PLATFORM_AR) rcs $@ $^
-include $(PLATFORM_OBJECTS:.o=.d)
