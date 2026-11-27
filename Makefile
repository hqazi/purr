NVIM ?= nvim

.PHONY: check test demo

check: test

test:
	$(NVIM) -l tests/run.lua

# Build the demo repo: make demo DIR=/tmp/purr-demo
demo:
	fixtures/make-demo-repo.sh $(DIR)
