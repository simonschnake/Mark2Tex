.DEFAULT_GOAL := dist

LUA ?= lua
PACKAGE ?= mark2tex
VERSION ?= 0.2.0
REVISION ?= 2
DIST_DIR ?= dist
DIST_BUILD_DIR := $(DIST_DIR)/build/$(PACKAGE)
DIST_ARCHIVE := $(DIST_DIR)/$(PACKAGE).tar.xz
OVERLEAF_BUILD_DIR := $(DIST_DIR)/build/$(PACKAGE)-overleaf
OVERLEAF_ARCHIVE := $(DIST_DIR)/$(PACKAGE)-overleaf.zip
TLMGR_USER_TREE ?= $(abspath $(DIST_DIR)/tlmgr-usertree)

.PHONY: test coverage coverage-cli parser-diff golden-update fuzz latex-smoke latex-lecture lecture-handout lecture-slides lecture-blocks cli-texlua install-cli uninstall-cli cli-dist-check dist overleaf-zip clean-dist tlmgr-install-dry-run

test:
	$(LUA) tests/run.lua
	$(LUA) tests/golden.lua
	@$(MAKE) --no-print-directory fuzz FUZZ_SAMPLES=$(TEST_FUZZ_SAMPLES)

# make test runs a short fuzz pass; make fuzz runs a long one.
TEST_FUZZ_SAMPLES ?= 2000

# Line coverage of src/mark2tex/*.tl from the unit, golden and a short fuzz
# run; annotated listings land in tests/tmp/coverage/. Fails below COVERAGE_MIN.
COVERAGE_MIN ?= 99.5
coverage: teal-check
	@rm -f tests/tmp/coverage.hits
	$(TEXLUA) tests/coverage.lua run tests/run.lua >/dev/null
	$(TEXLUA) tests/coverage.lua run tests/golden.lua >/dev/null
	$(TEXLUA) tests/coverage.lua run tests/fuzz.lua 300 $(FUZZ_SEED) >/dev/null
	$(TEXLUA) tests/coverage.lua report $(COVERAGE_MIN)

# Line coverage of the CLI from its end-to-end suite. A texlua shim first in
# PATH sends every run of mark2tex-cli.lua through tests/coverage.lua: the
# shebang, the watch hooks and nested processes all find texlua there.
COVERAGE_CLI_MIN ?= 98
COVERAGE_BIN := $(CURDIR)/tests/tmp/coverage-bin
coverage-cli: teal-check
	@set -e; real=$$(command -v $(TEXLUA)); \
	mkdir -p "$(COVERAGE_BIN)" "$(CURDIR)/tests/tmp/coverage-cli"; \
	find "$(CURDIR)/tests/tmp/coverage-cli" -name '*.hits' -type f -exec rm -f {} +; \
	{ echo '#!/bin/sh'; \
	  echo 'case "$$1" in */mark2tex-cli.lua|*/mark2tex) exec "'"$$real"'" "$(CURDIR)/tests/coverage.lua" run "$$@";; esac'; \
	  echo 'exec "'"$$real"'" "$$@"'; } > "$(COVERAGE_BIN)/texlua"; \
	chmod +x "$(COVERAGE_BIN)/texlua"; \
	PATH="$(COVERAGE_BIN):$$PATH" MARK2TEX_COVERAGE_DIR="$(CURDIR)/tests/tmp/coverage-cli" \
		"$$real" tests/cli_texlua.lua; \
	"$$real" tests/coverage.lua report-cli $(COVERAGE_CLI_MIN)

# Compare what the parser at PARSER_BASE (a git revision) and the current
# bundle make of every golden input, the CommonMark examples, a fuzz corpus
# and the Markdown files in PARSER_DIFF_EXTRA (a directory, e.g. a thesis).
PARSER_BASE ?= main
PARSER_DIFF_EXTRA ?=
# tex compares only TeX and warnings, loose also ignores blank lines.
PARSER_DIFF_MODE ?=
parser-diff: teal-check
	@mkdir -p tests/tmp
	@git show $(PARSER_BASE):mark2tex.lua > tests/tmp/parser-base.lua
	@$(TEXLUA) tests/fuzz.lua --corpus tests/tmp/parser-diff-corpus 3000
	@$(TEXLUA) tests/parser_diff.lua record tests/tmp/parser-base.lua tests/tmp/parser-base.record $(PARSER_DIFF_EXTRA)
	@$(TEXLUA) tests/parser_diff.lua record mark2tex.lua tests/tmp/parser-new.record $(PARSER_DIFF_EXTRA)
	@$(TEXLUA) tests/parser_diff.lua compare tests/tmp/parser-base.record tests/tmp/parser-new.record $(PARSER_DIFF_MODE)

# Accept intended output changes into tests/golden/ (review the diff first).
golden-update:
	$(LUA) tests/golden.lua --update

# Property-based fuzzing; failures are shrunk and written to tests/tmp/.
# FUZZ_JOBS processes run in parallel, each with its own seed (FUZZ_SEED,
# FUZZ_SEED+1, ...) and an equal share of FUZZ_SAMPLES.
FUZZ_SAMPLES ?= 16000
FUZZ_SEED ?= 20261128
FUZZ_JOBS ?= $(shell getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
fuzz:
	@mkdir -p tests/tmp; status=0; pids=""; \
	share=$$(( ($(FUZZ_SAMPLES) + $(FUZZ_JOBS) - 1) / $(FUZZ_JOBS) )); \
	for job in $$(seq 0 $$(( $(FUZZ_JOBS) - 1 ))); do \
		$(LUA) tests/fuzz.lua $$share $$(( $(FUZZ_SEED) + job )) > tests/tmp/fuzz-job-$$job.log 2>&1 & pids="$$pids $$!"; \
	done; \
	for pid in $$pids; do wait $$pid || status=1; done; \
	for job in $$(seq 0 $$(( $(FUZZ_JOBS) - 1 ))); do cat tests/tmp/fuzz-job-$$job.log; done; \
	exit $$status

TEAL_VERSION := 0.24.1
TEXLUA ?= texlua
TEAL_LOCAL := .luarocks/teal-$(TEAL_VERSION)/tl
ifeq ($(origin TL),undefined)
TL := $(shell command -v tl 2>/dev/null)
ifeq ($(TL),)
TL := $(TEXLUA) $(TEAL_LOCAL)
TEAL_PREREQUISITE := $(TEAL_LOCAL)
endif
endif
TEAL_SOURCES := $(filter-out %.d.tl,$(wildcard src/mark2tex/*.tl))
# The texlua CLI is compiled on its own, not bundled into mark2tex.lua, and
# made an executable texlua script.
CLI_SOURCE := src/cli/mark2tex-cli.tl
cli_gen = $(TEAL_GEN) -o "$(TEAL_BUILD_DIR)/cli.lua" $(CLI_SOURCE) >/dev/null; \
	{ printf '%s\n' '\#!/usr/bin/env texlua'; cat "$(TEAL_BUILD_DIR)/cli.lua"; } > "$(1)"
# Compiler settings (include path, gen target) live in tlconfig.lua.
TEAL_GEN = $(TL) gen --check

.PHONY: teal-version teal-gen teal-check
teal-version: $(TEAL_PREREQUISITE)
	@test "$$($(TL) --version)" = "$(TEAL_VERSION)" || { echo "Expected Teal $(TEAL_VERSION) (set TL to override the compiler command)" >&2; exit 1; }

$(TEAL_LOCAL): scripts/bootstrap-teal.sh
	sh scripts/bootstrap-teal.sh "$(TEAL_VERSION)" "$(@D)"

# Per-module Lua is an intermediate build product; only the bundle is committed.
TEAL_BUILD_DIR := build/teal
TEAL_MODULES := $(patsubst src/mark2tex/%.tl,$(TEAL_BUILD_DIR)/%.lua,$(TEAL_SOURCES))

# $(call teal_bundle,output.lua): compile every Teal module into $(TEAL_BUILD_DIR)
# and combine them into one bundle (see scripts/bundle.lua).
teal_bundle = mkdir -p $(TEAL_BUILD_DIR); \
	for src in $(TEAL_SOURCES); do \
		log=$$($(TEAL_GEN) -o "$(TEAL_BUILD_DIR)/$$(basename "$$src" .tl).lua" "$$src" 2>&1) || { echo "$$log" >&2; exit 1; }; \
	done; \
	$(LUA) scripts/bundle.lua "$(1)" "$(VERSION)" "$(TEAL_VERSION)" $(TEAL_MODULES)

# Regenerate the committed bundle after changing a Teal source.
teal-gen: teal-version
	@set -e; $(call teal_bundle,mark2tex.lua); echo "Wrote mark2tex.lua"
	@set -e; mkdir -p $(TEAL_BUILD_DIR); $(call cli_gen,mark2tex-cli.lua); chmod +x mark2tex-cli.lua; echo "Wrote mark2tex-cli.lua"

# Fail when the committed bundle does not match the Teal sources.
teal-check: teal-version
	@set -e; $(call teal_bundle,$(TEAL_BUILD_DIR)/bundle-check.lua); \
	if ! cmp -s mark2tex.lua "$(TEAL_BUILD_DIR)/bundle-check.lua"; then \
		diff -u mark2tex.lua "$(TEAL_BUILD_DIR)/bundle-check.lua" | head -40; \
		echo "mark2tex.lua is out of date; run 'make teal-gen'." >&2; exit 1; \
	fi; \
	$(call cli_gen,$(TEAL_BUILD_DIR)/cli-check.lua); \
	if ! cmp -s mark2tex-cli.lua "$(TEAL_BUILD_DIR)/cli-check.lua"; then \
		diff -u mark2tex-cli.lua "$(TEAL_BUILD_DIR)/cli-check.lua" | head -40; \
		echo "mark2tex-cli.lua is out of date; run 'make teal-gen'." >&2; exit 1; \
	fi

latex-smoke:
	cd tests/latex-smoke && TEXINPUTS=.:$(CURDIR): LUAINPUTS=$(CURDIR): lualatex -recorder -interaction=nonstopmode -halt-on-error main.tex
	cd tests/latex-smoke && TEXINPUTS=.:$(CURDIR): LUAINPUTS=$(CURDIR): lualatex -recorder -interaction=nonstopmode -halt-on-error main.tex
	grep -Eq '^INPUT (\./)?content\.md$$' tests/latex-smoke/main.fls
	grep -Eq '^INPUT (\./)?chapter\.md$$' tests/latex-smoke/main.fls
	! grep -Eq '^INPUT (\./)?excluded\.md$$' tests/latex-smoke/main.fls
	grep -Fq '\subsection{Smoke}' tests/latex-smoke/mark2tex-output/content_*.tex
	grep -Fq '\textbf{single}' tests/latex-smoke/mark2tex-output/content_*.tex
	grep -Fq '\textit{group}' tests/latex-smoke/mark2tex-output/content_*.tex
	$(LUA) tests/check_links_pdf.lua
	$(LUA) tests/check_footnotes.lua

latex-lecture: lecture-handout lecture-slides lecture-blocks
	cd tests/lecture && TEXINPUTS=.:$(CURDIR): LUAINPUTS=$(CURDIR): lualatex -interaction=nonstopmode -halt-on-error annotations.tex
	cd tests/lecture && TEXINPUTS=.:$(CURDIR): LUAINPUTS=$(CURDIR): lualatex -interaction=nonstopmode -halt-on-error -jobname=annotations-dozent '\def\LectureDozent{}\input{annotations.tex}'
	cd tests/lecture && TEXINPUTS=.:$(CURDIR): LUAINPUTS=$(CURDIR): lualatex -interaction=nonstopmode -halt-on-error -jobname=annotations-handout '\def\LectureHandout{}\input{annotations.tex}'
	cd tests/lecture && sh check-pdfs.sh

lecture-handout: LECTURE_JOB = handout
lecture-slides: LECTURE_JOB = folien
lecture-blocks: LECTURE_JOB = blocks
lecture-handout lecture-slides lecture-blocks:
	cd tests/lecture && TEXINPUTS=.:$(CURDIR): LUAINPUTS=$(CURDIR): lualatex -recorder -interaction=nonstopmode -halt-on-error $(LECTURE_JOB).tex

# End-to-end tests of the texlua CLI (needs latexmk, LuaLaTeX and pdftotext).
cli-texlua:
	$(TEXLUA) tests/cli_texlua.lua

# Link the CLI from this checkout as $(BINDIR)/mark2tex. The script finds
# mark2tex.sty, mark2tex.lua and templates/ beside its link target.
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
install-cli: mark2tex-cli.lua
	@mkdir -p "$(BINDIR)"
	@ln -sf "$(CURDIR)/mark2tex-cli.lua" "$(BINDIR)/mark2tex"
	@echo "Linked $(BINDIR)/mark2tex -> $(CURDIR)/mark2tex-cli.lua"

uninstall-cli:
	@if [ -L "$(BINDIR)/mark2tex" ] && [ "$$(readlink "$(BINDIR)/mark2tex")" = "$(CURDIR)/mark2tex-cli.lua" ]; then \
		rm "$(BINDIR)/mark2tex"; echo "Removed $(BINDIR)/mark2tex"; \
	else echo "$(BINDIR)/mark2tex is not a link to this checkout; left alone."; fi

# Install the TeX Live archive into a TEXMFHOME under dist/ and run the CLI
# tests against the installed command, outside this checkout's search paths.
CLI_DIST_CHECK_DIR := $(abspath $(DIST_DIR)/cli-dist-check)
cli-dist-check: $(DIST_ARCHIVE)
	@set -e; \
	check="$(CLI_DIST_CHECK_DIR)"; \
	mkdir -p "$$check/bin"; \
	xz -dc "$(DIST_ARCHIVE)" | tar -C "$$check" -xf -; \
	ln -sf "$$check/texmf-dist/scripts/mark2tex/mark2tex-cli.lua" "$$check/bin/mark2tex"; \
	export TEXMFHOME="$$check/texmf-dist" TEXINPUTS= LUAINPUTS=; \
	"$$check/bin/mark2tex" --version; \
	$(TEXLUA) "$(CURDIR)/tests/cli_texlua.lua" "$$check/bin/mark2tex"

dist: teal-check
	$(MAKE) test
	$(MAKE) "$(DIST_ARCHIVE)"

overleaf-zip: $(OVERLEAF_ARCHIVE)


$(DIST_ARCHIVE): mark2tex.sty mark2tex.lua mark2tex-cli.lua $(wildcard templates/*.tex) README.md LICENSE
	@mkdir -p "$(DIST_BUILD_DIR)/texmf-dist/tex/latex/mark2tex"
	@mkdir -p "$(DIST_BUILD_DIR)/texmf-dist/scripts/mark2tex"
	@mkdir -p "$(DIST_BUILD_DIR)/texmf-dist/doc/lualatex/mark2tex"
	@mkdir -p "$(DIST_BUILD_DIR)/tlpkg/tlpobj"
	@cp mark2tex.sty "$(DIST_BUILD_DIR)/texmf-dist/tex/latex/mark2tex/"
	@cp mark2tex.lua mark2tex-cli.lua "$(DIST_BUILD_DIR)/texmf-dist/scripts/mark2tex/"
	@cp templates/*.tex "$(DIST_BUILD_DIR)/texmf-dist/tex/latex/mark2tex/"
	@cp README.md LICENSE "$(DIST_BUILD_DIR)/texmf-dist/doc/lualatex/mark2tex/"
	@{ \
		echo "name $(PACKAGE)"; \
		echo "category Package"; \
		echo "revision $(REVISION)"; \
		echo "shortdesc Markdown-like fragments for LuaLaTeX documents"; \
		echo "longdesc Mark2TeX reads Markdown-like .md files during LuaLaTeX compilation,"; \
		echo "longdesc converts the supported LaTeX-oriented subset to TeX, and inputs"; \
		echo "longdesc the generated file back into the document."; \
		echo "depend latex"; \
		echo "depend luacode"; \
		echo "depend kvoptions"; \
		echo "depend ulem"; \
		echo "depend tools"; \
		echo "depend adjustbox"; \
		echo "depend pgf"; \
		echo "depend booktabs"; \
		echo "runfiles size=1"; \
		find "$(DIST_BUILD_DIR)/texmf-dist/tex" "$(DIST_BUILD_DIR)/texmf-dist/scripts" -type f | LC_ALL=C sort | sed 's#^$(DIST_BUILD_DIR)/# #'; \
		echo "docfiles size=1"; \
		find "$(DIST_BUILD_DIR)/texmf-dist/doc" -type f | LC_ALL=C sort | sed 's#^$(DIST_BUILD_DIR)/# #'; \
		echo "catalogue-license mit"; \
		echo "catalogue-version $(VERSION)"; \
	} > "$(DIST_BUILD_DIR)/tlpkg/tlpobj/$(PACKAGE).tlpobj"
	@COPYFILE_DISABLE=1 tar -C "$(DIST_BUILD_DIR)" -cf - texmf-dist tlpkg | xz -9e > "$(DIST_ARCHIVE)"
	@echo "Built $(DIST_ARCHIVE)"

$(OVERLEAF_ARCHIVE): mark2tex.sty mark2tex.lua README.md LICENSE
	@mkdir -p "$(OVERLEAF_BUILD_DIR)"
	@cp mark2tex.sty mark2tex.lua README.md LICENSE "$(OVERLEAF_BUILD_DIR)/"
	@cd "$(OVERLEAF_BUILD_DIR)" && zip -qr "$(abspath $(OVERLEAF_ARCHIVE))" mark2tex.sty mark2tex.lua README.md LICENSE
	@echo "Built $(OVERLEAF_ARCHIVE)"

tlmgr-install-dry-run: dist
	@if [ ! -f "$(TLMGR_USER_TREE)/tlpkg/texlive.tlpdb" ]; then \
		tlmgr --usermode --usertree "$(TLMGR_USER_TREE)" init-usertree; \
	fi
	tlmgr --usermode --usertree "$(TLMGR_USER_TREE)" install --dry-run --file "$(DIST_ARCHIVE)"

clean-dist:
	rm -rf "$(DIST_DIR)"
