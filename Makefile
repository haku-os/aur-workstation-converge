PREFIX ?= /usr
DESTDIR ?=
PKGNAME := workstation-converge
LIBDIR := $(PREFIX)/lib/$(PKGNAME)
DATADIR := $(PREFIX)/share/$(PKGNAME)

SHELL_FILES := \
	bin/$(PKGNAME) \
	lib/common.sh \
	lib/user-provisioning.sh \
	lib/layers/*.sh \
	tests/*.sh

.PHONY: install test check

install:
	install -Dm755 bin/$(PKGNAME) "$(DESTDIR)$(PREFIX)/bin/$(PKGNAME)"
	install -Dm644 lib/common.sh "$(DESTDIR)$(LIBDIR)/common.sh"
	install -Dm644 lib/user-provisioning.sh "$(DESTDIR)$(LIBDIR)/user-provisioning.sh"
	install -d "$(DESTDIR)$(LIBDIR)/layers"
	install -m644 lib/layers/*.sh "$(DESTDIR)$(LIBDIR)/layers/"
	@if [ -d share/system ] && [ -n "$$(ls -A share/system 2>/dev/null)" ]; then \
		install -d "$(DESTDIR)$(DATADIR)/system"; \
		cp -a share/system/. "$(DESTDIR)$(DATADIR)/system/"; \
	fi

test:
	bash tests/test-cli.sh
	bash tests/test-user-provisioning.sh
	@for t in tests/test-layer-*.sh; do \
		if [ -f "$$t" ]; then bash "$$t"; fi; \
	done

check:
	bash -n $(SHELL_FILES)
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x -e SC1091,SC2034 $(SHELL_FILES); \
	fi
