PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
TEST_BUILD := $(PROJECT_DIR)/build/bearssl-tests
TEST_CC ?= $(shell xcrun --sdk macosx --find clang)
TEST_SDK ?= $(shell xcrun --sdk macosx --show-sdk-path)
TEST_CFLAGS := -isysroot $(TEST_SDK) -std=c11 -ffreestanding -O2 -g -Wall -Wextra -Werror \
	-Wno-deprecated-declarations -DMAX_CPUS=4 -DXNU_KERNEL_PRIVATE=1 \
	-DCONFIG_CRYPTO_BEARSSL=1 -DCRYPTO_SHA2=1 \
	-DCC_USE_ASM=0 -DCC_DIT_MAYBE_SUPPORTED=0 -DCC_FIPSPOST_TRACE=0 \
	-D__STDC_WANT_LIB_EXT1__=1 \
	-I$(PROJECT_DIR)/support/bearssl-test-include \
	-idirafter $(PROJECT_DIR)/xnu/EXTERNAL_HEADERS \
	-I$(PROJECT_DIR)/xnu/libkern -I$(PROJECT_DIR)/xnu/libkern/crypto \
	-I$(PROJECT_DIR)/bearssl/inc
TEST_SOURCES := $(PROJECT_DIR)/support/bearssl-random-test.c \
	$(PROJECT_DIR)/xnu/osfmk/prng/bearssl_prng.c \
	$(PROJECT_DIR)/xnu/libkern/crypto/bearssl_rand.c \
	$(PROJECT_DIR)/xnu/osfmk/corecrypto/cc_clear.c

.PHONY: test
test:
	$(MAKE) -f $(PROJECT_DIR)/support/bearssl.mk
	$(MAKE) -f $(PROJECT_DIR)/support/digests.mk test
	mkdir -p $(TEST_BUILD)
	$(TEST_CC) $(TEST_CFLAGS) $(TEST_EXTRA_CFLAGS) $(TEST_SOURCES) \
		$(PROJECT_DIR)/build/bearssl/libbearssl_kernel.a -o $(TEST_BUILD)/random-test
	$(TEST_BUILD)/random-test
	$(TEST_CC) $(TEST_CFLAGS) $(PROJECT_DIR)/support/network-crypto-test.c \
		$(PROJECT_DIR)/build/bearssl/libbearssl_kernel.a -o $(TEST_BUILD)/network-test
	$(TEST_BUILD)/network-test
