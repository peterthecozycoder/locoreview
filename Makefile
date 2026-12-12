.PHONY: test format format-check lint check

PLENARY_PATH ?= .deps/plenary.nvim
LUA_DIRS := lua plugin tests

test:
	PLENARY_PATH="$(PLENARY_PATH)" nvim --headless -u tests/minimal_init.lua -c "lua require('plenary.test_harness').test_directory('tests', { minimal_init = 'tests/minimal_init.lua' })"

format:
	stylua $(LUA_DIRS)

format-check:
	stylua --check $(LUA_DIRS)

lint:
	luacheck $(LUA_DIRS)

check: format-check lint test
