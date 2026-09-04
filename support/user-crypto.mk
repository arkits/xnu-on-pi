# CodeDirectory hashing for dyld, using the same pinned BearSSL source as XNU.
.DEFAULT_GOAL := all
include $(dir $(lastword $(MAKEFILE_LIST)))runtime-version.mk
USER_SDK ?= /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
CRYPTO_BUILD := $(PROJECT_DIR)/build/user-crypto
CRYPTO_SRC := $(PROJECT_DIR)/bearssl
CRYPTO_SOURCES := hash/sha1.c hash/sha2small.c hash/sha2big.c \
    codec/dec32be.c codec/enc32be.c codec/dec64be.c codec/enc64be.c
CRYPTO_OBJECTS := $(addprefix $(CRYPTO_BUILD)/,$(CRYPTO_SOURCES:.c=.o))
.PHONY: all
all: $(CRYPTO_BUILD)/libdigest.a
$(CRYPTO_BUILD)/%.o: $(CRYPTO_SRC)/src/%.c $(PROJECT_DIR)/support/user-crypto.mk $(RUNTIME_VERSION_INPUTS)
	mkdir -p $(@D)
	xcrun clang -target arm64-apple-macos$(RUNTIME_MACOS) -mcpu=cortex-a72 -isysroot $(USER_SDK) \
	    -std=c99 -Os -g -D_FORTIFY_SOURCE=0 -fno-builtin -fno-stack-protector -Wall -Wextra -Werror \
	    -I$(CRYPTO_SRC)/inc -I$(CRYPTO_SRC)/src -MMD -MP -c $< -o $@
$(CRYPTO_BUILD)/libdigest.a: $(CRYPTO_OBJECTS)
	xcrun ar rcs $@ $^
-include $(CRYPTO_OBJECTS:.o=.d)
