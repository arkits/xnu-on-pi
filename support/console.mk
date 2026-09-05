# Script-driven PID 1 and source-built zsh session, with sh recovery.
.DEFAULT_GOAL := all
include $(dir $(lastword $(MAKEFILE_LIST)))runtime-version.mk
CONSOLE := $(PROJECT_DIR)/build/console
CONSOLE_TREE := $(PROJECT_DIR)/build/root/console-tree
SHELL_COMMANDS := $(shell python3 -c 'import json; print(" ".join(json.load(open("$(PROJECT_DIR)/support/shell-commands.json"))))')
CONSUMERS := launchd sh console-probe random-probe zsh vim less $(SHELL_COMMANDS)
CONSOLE_AUDIT := --root $(CONSOLE_TREE) --executable /sbin/launchd \
    --executable /bin/sh --executable /bin/zsh --executable /bin/vim --executable /bin/less --executable /usr/libexec/console-probe --executable /usr/libexec/random-probe \
    $(foreach name,$(SHELL_COMMANDS),--executable /bin/$(name)) \
    --report $(PROJECT_DIR)/build/console-runtime-audit.json
.PHONY: all userland root gate audit

all:
	$(MAKE) -f $(PROJECT_DIR)/support/bearssl.mk
	$(MAKE) -f $(PROJECT_DIR)/support/kernel.mk
	$(MAKE) -f $(PROJECT_DIR)/support/runtime.mk all
	$(MAKE) -f $(PROJECT_DIR)/support/console.mk userland

# Incremental entry point once the kernel and runtime archives are prepared.
userland:
	python3 $(PROJECT_DIR)/support/session-build.py
	python3 $(PROJECT_DIR)/support/apple-sources.py
	python3 $(PROJECT_DIR)/support/console-build.py objects
	python3 $(PROJECT_DIR)/support/link-runtime.py --profile console \
	    $(foreach name,$(CONSUMERS),--consumer $(CONSOLE)/$(name)-all.o)
	python3 $(PROJECT_DIR)/support/console-build.py link
	python3 $(PROJECT_DIR)/support/console-build.py stage-root
	$(MAKE) -f $(PROJECT_DIR)/support/console.mk audit

audit:
	python3 $(PROJECT_DIR)/support/audit-runtime.py $(CONSOLE_AUDIT)
	python3 $(PROJECT_DIR)/support/audit-user-instructions.py \
	    $(CONSOLE_TREE)/sbin/launchd $(CONSOLE_TREE)/bin/* \
	    $(CONSOLE_TREE)/usr/libexec/console-probe $(CONSOLE_TREE)/usr/libexec/random-probe $(CONSOLE_TREE)/usr/lib/dyld \
	    $(CONSOLE_TREE)/usr/lib/libSystem.B.dylib $(CONSOLE_TREE)/usr/lib/system/*.dylib

root: userland
	python3 $(PROJECT_DIR)/support/root-image.py --tree $(CONSOLE_TREE) \
	    --output $(PROJECT_DIR)/build/root/console.hfs --size 16m

gate: root
	$(MAKE) -C $(PROJECT_DIR)/loader TEST_ENTROPY=1 ROOT_IMAGE=../build/root/console.hfs all
	python3 $(PROJECT_DIR)/support/console-test.py --no-sockets --session
