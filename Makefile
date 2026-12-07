.PHONY: lint test check
SHELL_FILES := lib/*.sh scripts/*.sh tests/*.sh

lint:
	shellcheck -x $(SHELL_FILES)

test:
	bash tests/run_tests.sh

check: lint test
