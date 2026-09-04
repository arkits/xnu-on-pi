# All runtime version inputs come from the immutable release lock.
PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
RUNTIME_VERSION_INPUTS := $(PROJECT_DIR)/support/runtime-version.mk \
    $(PROJECT_DIR)/support/apple-sources.py $(PROJECT_DIR)/support/apple-sources.json \
    $(PROJECT_DIR)/support/apple-release.json
RUNTIME_VERSIONS := $(shell python3 $(PROJECT_DIR)/support/apple-sources.py --versions)
ifneq ($(words $(RUNTIME_VERSIONS)),4)
$(error Unable to read the verified Apple release lock)
endif
RUNTIME_MACOS := $(word 1,$(RUNTIME_VERSIONS))
RUNTIME_XNU_VERSION := $(word 2,$(RUNTIME_VERSIONS))
RUNTIME_DYLD_VERSION := $(word 3,$(RUNTIME_VERSIONS))
RUNTIME_PTHREAD_VERSION := $(word 4,$(RUNTIME_VERSIONS))
