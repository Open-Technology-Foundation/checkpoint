# Makefile - Install checkpoint directory snapshot utility
# BCS1212 compliant

PREFIX  ?= /usr/local
BINDIR  ?= $(PREFIX)/bin
MANDIR  ?= $(PREFIX)/share/man/man1
COMPDIR ?= /etc/bash_completion.d
DESTDIR ?=

# Completion path used by the retired install.sh; 'uninstall' clears it so an
# old install cannot leave a duplicate completion behind.
LEGACY_COMPDIR ?= /usr/share/bash-completion/completions

# Directory of this Makefile (trailing slash). Anchors source paths so
# 'make install' works regardless of invoking CWD and never picks up a
# like-named file from a parent directory.
srcdir := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))

.PHONY: all install uninstall check test lint deps help

all: help

install: deps
	install -d $(DESTDIR)$(BINDIR)
	install -m 755 $(srcdir)checkpoint $(DESTDIR)$(BINDIR)/checkpoint
	ln -sf checkpoint $(DESTDIR)$(BINDIR)/chkpoint
	install -d $(DESTDIR)$(MANDIR)
	install -m 644 $(srcdir)checkpoint.1 $(DESTDIR)$(MANDIR)/checkpoint.1
	@# Bash completion (skip if COMPDIR absent on this system)
	@if [ -d $(DESTDIR)$(COMPDIR) ]; then \
	  install -m 644 $(srcdir)checkpoint.bash_completion $(DESTDIR)$(COMPDIR)/checkpoint; \
	  ln -sf checkpoint $(DESTDIR)$(COMPDIR)/chkpoint; \
	else \
	  echo 'completion: $(DESTDIR)$(COMPDIR) not present, skipped'; \
	fi
	@# Refresh the man database for live (non-staged) installs only
	@if [ -z "$(DESTDIR)" ] && command -v mandb >/dev/null 2>&1; then mandb -q || true; fi
	@if [ -z "$(DESTDIR)" ]; then $(MAKE) --no-print-directory check; fi

uninstall:
	rm -f $(DESTDIR)$(BINDIR)/checkpoint
	rm -f $(DESTDIR)$(BINDIR)/chkpoint
	rm -f $(DESTDIR)$(MANDIR)/checkpoint.1
	rm -f $(DESTDIR)$(COMPDIR)/checkpoint
	rm -f $(DESTDIR)$(COMPDIR)/chkpoint
	@# Legacy completion path used by the retired install.sh
	rm -f $(DESTDIR)$(LEGACY_COMPDIR)/checkpoint
	rm -f $(DESTDIR)$(LEGACY_COMPDIR)/chkpoint
	@if [ -z "$(DESTDIR)" ] && command -v mandb >/dev/null 2>&1; then mandb -q || true; fi

check:
	@command -v checkpoint >/dev/null 2>&1 \
	  || { echo 'checkpoint: NOT FOUND (check PATH)'; exit 1; }
	@command -v chkpoint >/dev/null 2>&1 \
	  || { echo 'chkpoint: NOT FOUND (check PATH)'; exit 1; }
	@echo "checkpoint: OK ($$(checkpoint --version 2>&1 | head -1))"

deps:
	@missing=''; \
	for c in rsync find stat; do \
	  command -v $$c >/dev/null 2>&1 || missing="$$missing $$c"; \
	done; \
	if [ -n "$$missing" ]; then \
	  echo "missing required commands:$$missing"; \
	  echo 'install with: apt-get install rsync findutils coreutils'; \
	  exit 1; \
	fi

test:
	cd $(srcdir) && ./run_all_tests.sh

lint:
	cd $(srcdir) && shellcheck checkpoint checkpoint.bash_completion run_all_tests.sh

help:
	@echo 'Usage: make [target]'
	@echo ''
	@echo 'Targets:'
	@echo '  install     Install checkpoint to $(PREFIX)'
	@echo '  uninstall   Remove installed files'
	@echo '  check       Verify installation'
	@echo '  deps        Report missing required commands'
	@echo '  test        Run the BATS test suite'
	@echo '  lint        Run shellcheck'
	@echo '  help        Show this message (default)'
	@echo ''
	@echo 'Variables:'
	@echo '  PREFIX=$(PREFIX)'
	@echo '  BINDIR=$(BINDIR)'
	@echo '  MANDIR=$(MANDIR)'
	@echo '  COMPDIR=$(COMPDIR)'
	@echo '  DESTDIR=$(DESTDIR)'
