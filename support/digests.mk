PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
DIGEST_BUILD := $(PROJECT_DIR)/build/digests
DIGEST_CC ?= $(shell xcrun --sdk macosx --find clang)
DIGEST_SDK ?= $(shell xcrun --sdk macosx --show-sdk-path)
DIGEST_ARCHIVE := $(PROJECT_DIR)/build/bearssl/libbearssl_kernel.a
DIGEST_SOURCES := $(PROJECT_DIR)/support/digest-test.c \
	$(PROJECT_DIR)/xnu/libkern/crypto/bearssl_digest.c \
	$(PROJECT_DIR)/xnu/osfmk/corecrypto/cc_clear.c

.PHONY: test FORCE
test: $(DIGEST_BUILD)/digest-test
	$<

$(DIGEST_BUILD):
	mkdir -p $@

$(DIGEST_ARCHIVE): FORCE
	$(MAKE) -f $(PROJECT_DIR)/support/bearssl.mk

$(DIGEST_BUILD)/digest-test: $(DIGEST_SOURCES) $(DIGEST_ARCHIVE) $(PROJECT_DIR)/support/digests.mk $(PROJECT_DIR)/xnu/libkern/crypto/bearssl_backend.h FORCE | $(DIGEST_BUILD)
	$(DIGEST_CC) -isysroot $(DIGEST_SDK) -std=c11 -O2 -Wno-deprecated-declarations $(DIGEST_EXTRA_CFLAGS) \
		-DCC_USE_ASM=0 -DCC_DIT_MAYBE_SUPPORTED=0 -DCC_FIPSPOST_TRACE=0 \
		-D__STDC_WANT_LIB_EXT1__=1 -DCONFIG_CRYPTO_BEARSSL=1 -DCRYPTO_SHA2=1 \
		-idirafter $(PROJECT_DIR)/xnu/EXTERNAL_HEADERS -I$(PROJECT_DIR)/xnu/libkern \
		-I$(PROJECT_DIR)/bearssl/inc $(DIGEST_SOURCES) $(DIGEST_ARCHIVE) -o $@
