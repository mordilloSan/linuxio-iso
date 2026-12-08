.PHONY: help check test deb iso iso-test test-vm
.DEFAULT_GOAL := help

# Read here, before any include, so it names this file even when MAKEFILES loads others.
THIS_MAKEFILE := $(lastword $(MAKEFILE_LIST))

# The Check workflow runs make check and make test on every pull request.
SHELL_FILES := $(wildcard iso/build.sh iso/deps.sh iso/files/late.sh package/build.sh package/root/DEBIAN/p* package/root/usr/sbin/* test/vm.sh test/remote/*.sh)

help: ## List the targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z_-]+:.*## / {printf " %-9s %s\n", $$1, $$2}' $(THIS_MAKEFILE)

check: ## Lint the shell scripts
	@if [ -n "$(SHELL_FILES)" ]; then shellcheck -x $(SHELL_FILES) && shfmt -d $(SHELL_FILES); fi

test: ## Run the unit tests
	@python3 -m unittest discover -s test

deb: ## Build the linuxio-iso-tools package into dist/
	@./package/build.sh dist

iso: ## Build the installer ISO into dist/
	@./iso/build.sh

iso-test: ## Build the test ISO: make iso-test KEY=<public key file>
	@./iso/build.sh --test "$(KEY)"

test-vm: ## Install the ISO in a VM and pull its disks: make test-vm [CASES="install disks"]
	@./test/vm.sh $(CASES)
