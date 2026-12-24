# Build once. The standalone server owns stdin, stdout and compiler analysis.
PREFIX ?= $(HOME)/.local
MOIL ?= moil
MOIL_SOURCE ?= ../moil
export MOIL MOIL_SOURCE
SOURCES := $(wildcard src/*.moi runtime/*.moi)
COMPILER_INPUTS := $(shell if test -f "$(MOIL_SOURCE)/bootstrap/compiler-modules.list"; then find "$(MOIL_SOURCE)/bootstrap/src" "$(MOIL_SOURCE)/bootstrap/runtime" "$(MOIL_SOURCE)/bootstrap/library" -name '*.moi'; fi)

.PHONY: all install run test check test-compiler test-install benchmark
all: build/mois-lsp

build/mois-lsp: VERSION scripts/platform scripts/version scripts/build-server scripts/library-index.awk $(SOURCES) $(COMPILER_INPUTS) $(wildcard $(MOIL_SOURCE)/bootstrap/*-modules.list)
	@scripts/build-server >&2

install: build/mois-lsp
	install -d "$(DESTDIR)$(PREFIX)/bin"
	install -m 755 build/mois-lsp "$(DESTDIR)$(PREFIX)/bin/mois-lsp"

run: build/mois-lsp
	@exec ./build/mois-lsp

test: build/mois-lsp
	./build/mois-lsp --self-test
	sh tests/drive.sh ./build/mois-lsp

test-compiler: export MOIL_FIXTURES = $(MOIL_SOURCE)/bootstrap/fixtures
test-compiler: test

test-install: build/mois-lsp
	sh tests/build-server.sh
	sh tests/portable-install.sh
	@scripts/package
	sh tests/install.sh

check: test

benchmark: build/mois-lsp
	python3 tests/performance.py ./build/mois-lsp
