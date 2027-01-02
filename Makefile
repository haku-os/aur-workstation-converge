PREFIX ?= /usr
DESTDIR ?=
PKGNAME := workstation-converge
LIBDIR := $(PREFIX)/lib/$(PKGNAME)
DATADIR := $(PREFIX)/share/$(PKGNAME)

SHELL_FILES := \
	bin/$(PKGNAME) \
	bin/workstation-regen-user \
	bin/workstation-home-diff \
	bin/workstation-remove-user \
	lib/common.sh \
	lib/user-provisioning.sh \
	lib/sudoers.sh \
	lib/session-home.sh \
	lib/profiles.sh \
	lib/system/*.sh \
	lib/layers/*.sh \
	lib/desktops/*.sh \
	tests/*.sh

.PHONY: install test check

install:
	install -Dm755 bin/$(PKGNAME) "$(DESTDIR)$(PREFIX)/bin/$(PKGNAME)"
	install -Dm755 bin/workstation-regen-user "$(DESTDIR)$(PREFIX)/bin/workstation-regen-user"
	install -Dm755 bin/workstation-home-diff "$(DESTDIR)$(PREFIX)/bin/workstation-home-diff"
	install -Dm755 bin/workstation-remove-user "$(DESTDIR)$(PREFIX)/bin/workstation-remove-user"
	install -Dm644 lib/common.sh "$(DESTDIR)$(LIBDIR)/common.sh"
	install -Dm644 lib/user-provisioning.sh "$(DESTDIR)$(LIBDIR)/user-provisioning.sh"
	install -Dm644 lib/sudoers.sh "$(DESTDIR)$(LIBDIR)/sudoers.sh"
	install -Dm644 lib/session-home.sh "$(DESTDIR)$(LIBDIR)/session-home.sh"
	install -Dm644 lib/profiles.sh "$(DESTDIR)$(LIBDIR)/profiles.sh"
	install -d "$(DESTDIR)$(LIBDIR)/system"
	install -m644 lib/system/*.sh "$(DESTDIR)$(LIBDIR)/system/"
	install -Dm644 share/keys/haku-arch.pub.asc "$(DESTDIR)$(DATADIR)/keys/haku-arch.pub.asc"
	install -Dm644 share/system/etc/pam.d/system-login "$(DESTDIR)$(DATADIR)/pam/system-login"
	install -d "$(DESTDIR)$(LIBDIR)/layers"
	install -m644 lib/layers/*.sh "$(DESTDIR)$(LIBDIR)/layers/"
	install -d "$(DESTDIR)$(LIBDIR)/desktops"
	install -m644 lib/desktops/*.sh "$(DESTDIR)$(LIBDIR)/desktops/"
	@if [ -d share/system ]; then \
		for top in etc opt usr; do \
			if [ -d "share/system/$$top" ]; then \
				install -d "$(DESTDIR)/$$top"; \
				cp -a "share/system/$$top/." "$(DESTDIR)/$$top/"; \
			fi; \
		done; \
		find "$(DESTDIR)/etc" -type d -exec chmod 0755 {} +; \
		find "$(DESTDIR)/etc" -type f -exec chmod 0644 {} +; \
		if [ -f "$(DESTDIR)/etc/profile.d/android.sh" ]; then chmod 0755 "$(DESTDIR)/etc/profile.d/android.sh"; fi; \
		if [ -f "$(DESTDIR)/etc/ufw/before.rules" ]; then chmod 0640 "$(DESTDIR)/etc/ufw/before.rules"; fi; \
		if [ -d "$(DESTDIR)/etc/sudoers.d" ]; then \
			chmod 0750 "$(DESTDIR)/etc/sudoers.d"; \
			find "$(DESTDIR)/etc/sudoers.d" -type f -exec chmod 0440 {} +; \
		fi; \
		if [ -d "$(DESTDIR)/usr/bin" ]; then \
			chmod 0755 "$(DESTDIR)/usr/bin"; \
			find "$(DESTDIR)/usr/bin" -type f -exec chmod 0755 {} +; \
		fi; \
		if [ -d "$(DESTDIR)/usr/share/sddm/themes/rice" ]; then \
			find "$(DESTDIR)/usr/share/sddm/themes/rice" -type d -exec chmod 0755 {} +; \
			find "$(DESTDIR)/usr/share/sddm/themes/rice" -type f -exec chmod 0644 {} +; \
		fi; \
		rm -f \
			"$(DESTDIR)/etc/systemd/system/greetd.service" \
			"$(DESTDIR)/etc/sudoers.d/vpn" \
			"$(DESTDIR)/usr/bin/vpn" \
			"$(DESTDIR)/etc/systemd/system/vpn-update.service" \
			"$(DESTDIR)/etc/systemd/system/vpn-update.timer" \
			"$(DESTDIR)/etc/greetd/config.toml" \
			"$(DESTDIR)/etc/pam.d/su" \
			"$(DESTDIR)/etc/pam.d/system-login" \
			"$(DESTDIR)/etc/ufw/before.rules" \
			"$(DESTDIR)/opt/zen-browser-bin/distribution/policies.json" \
			"$(DESTDIR)/usr/share/icons/default/index.theme"; \
		rmdir -p --ignore-fail-on-non-empty \
			"$(DESTDIR)/etc/greetd" \
			"$(DESTDIR)/etc/pam.d" \
			"$(DESTDIR)/etc/ufw" \
			"$(DESTDIR)/opt/zen-browser-bin/distribution" \
			"$(DESTDIR)/usr/share/icons/default" 2>/dev/null || true; \
	fi

test:
	bash tests/test-cli.sh
	bash tests/test-user-provisioning.sh
	bash tests/test-sudoers.sh
	bash tests/test-users.sh
	bash tests/test-regen-user.sh
	bash tests/test-home-diff.sh
	bash tests/test-clavis.sh
	bash tests/test-alexsh.sh
	bash tests/test-profiles.sh
	bash tests/test-system-repo-packages.sh
	bash tests/test-system-extras-storage-multiuser.sh
	bash tests/test-remove-user.sh
	bash tests/test-rv-blockers.sh
	@for t in tests/test-layer-*.sh; do \
		if [ -f "$$t" ]; then bash "$$t"; fi; \
	done

check:
	bash -n $(SHELL_FILES)
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x -e SC1091,SC2034 $(SHELL_FILES); \
	fi
