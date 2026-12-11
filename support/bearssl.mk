# Minimal unmodified BearSSL archive for the standalone XNU provider.
PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
BEARSSL_SRC := $(PROJECT_DIR)/bearssl
BEARSSL_BUILD := $(PROJECT_DIR)/build/bearssl
BEARSSL_CC ?= $(shell xcrun --sdk macosx --find clang)
BEARSSL_AR ?= $(shell xcrun --find ar)
BEARSSL_SDK ?= $(shell xcrun --sdk macosx --show-sdk-path)
BEARSSL_ARCH_FLAGS ?= -arch arm64 -mcpu=cortex-a72 -mgeneral-regs-only
BEARSSL_CFLAGS := $(BEARSSL_ARCH_FLAGS) -isysroot $(BEARSSL_SDK) \
	-std=c99 -Os -g -mkernel -ffreestanding -fno-builtin -fno-common \
	-fno-stack-protector -Wall -Wextra -Werror \
	-I$(BEARSSL_SRC)/inc -I$(BEARSSL_SRC)/src
BEARSSL_SOURCES := hash/md5.c hash/sha1.c hash/sha2small.c hash/sha2big.c \
	mac/hmac.c rand/hmac_drbg.c \
	symcipher/aes_ct.c symcipher/aes_ct_enc.c symcipher/aes_ct_cbcenc.c \
	codec/dec32le.c codec/enc32le.c codec/dec32be.c codec/enc32be.c codec/dec64be.c codec/enc64be.c
BEARSSL_OBJECTS := $(addprefix $(BEARSSL_BUILD)/,$(BEARSSL_SOURCES:.c=.o))

.PHONY: all
all: $(BEARSSL_BUILD)/libbearssl_kernel.a

$(BEARSSL_BUILD)/%.o: $(BEARSSL_SRC)/src/%.c $(PROJECT_DIR)/support/bearssl.mk
	mkdir -p $(@D)
	$(BEARSSL_CC) $(BEARSSL_CFLAGS) -MMD -MP -c $< -o $@

$(BEARSSL_BUILD)/libbearssl_kernel.a: $(BEARSSL_OBJECTS)
	rm -f $@
	$(BEARSSL_AR) rcs $@ $^

-include $(BEARSSL_OBJECTS:.o=.d)
