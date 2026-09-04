PROJECT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
.PHONY: test
test:
	mkdir -p $(PROJECT_DIR)/build/entropy-tests
	xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -DENTROPY_HOST_TEST \
	    -I$(PROJECT_DIR)/xnu/pexpert/pexpert $(PROJECT_DIR)/support/rng200-test.c \
	    $(PROJECT_DIR)/loader/Entropy.c -o $(PROJECT_DIR)/build/entropy-tests/rng200-test
	$(PROJECT_DIR)/build/entropy-tests/rng200-test
	xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -I$(PROJECT_DIR)/support \
	    -I$(PROJECT_DIR)/xnu/pexpert -I$(PROJECT_DIR)/xnu/osfmk \
	    $(PROJECT_DIR)/support/bcm2712-entropy-test.c -o $(PROJECT_DIR)/build/entropy-tests/runtime-test
	$(PROJECT_DIR)/build/entropy-tests/runtime-test
