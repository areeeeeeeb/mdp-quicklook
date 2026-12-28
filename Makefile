# MDP Quick Look — build, install and release.
#
#   make install     build and install into /Applications (no Apple account needed)
#   make uninstall   remove the app and its Quick Look extensions
#   make release     build a distributable zip (see scripts/release.sh)
#   make project     regenerate MDPQuickLook.xcodeproj from project.yml (needs xcodegen)
#   make render      build the mdprender CLI into build/
#
# Variables: INSTALL_DIR (default /Applications), XCODEBUILD_FLAGS (extra xcodebuild settings).
#
# Notes
# - Before a release, bump MARKETING_VERSION in project.yml and run `make project`.
# - Logs: log stream --predicate 'subsystem == "io.github.areeeeeeeb.MDPQuickLook"'
# - Every Xcode build registers an extra copy of the extensions, and two copies can stop Quick Look
#   using either. `make install` removes it. By hand: `pluginkit -m -A -v -D | grep MDPQuickLook`,
#   then `pluginkit -r <path>`.

APP         := MDPQuickLook
INSTALL_DIR ?= /Applications
INSTALLED   := $(INSTALL_DIR)/$(APP).app
# Outside the repo on purpose: iCloud-synced folders add file attributes that break code signing.
DERIVED     := $(HOME)/Library/Developer/Xcode/DerivedData/$(APP)-make
BUILT       := $(DERIVED)/Build/Products/Release/$(APP).app
LSREGISTER  := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: build install uninstall release project render clean

build:
	@echo "Building MDP Quick Look…"
	@xcodebuild -quiet -project $(APP).xcodeproj -scheme $(APP) -configuration Release -destination "generic/platform=macOS" \
		-derivedDataPath "$(DERIVED)" $(XCODEBUILD_FLAGS) build
	@# Xcode registers the build product with macOS; two registered copies confuse Quick Look.
	@pluginkit -r "$(BUILT)"/Contents/PlugIns/*.appex 2>/dev/null || true
	@$(LSREGISTER) -u "$(BUILT)" 2>/dev/null || true

install: build
	@if [ -d "$(INSTALLED)" ]; then \
		pluginkit -r "$(INSTALLED)"/Contents/PlugIns/*.appex 2>/dev/null || true; \
		$(LSREGISTER) -u "$(INSTALLED)" 2>/dev/null || true; \
		rm -rf "$(INSTALLED)"; \
	fi
	@echo "Installing to $(INSTALL_DIR)…"
	@ditto "$(BUILT)" "$(INSTALLED)"
	@$(LSREGISTER) -f "$(INSTALLED)"
	@pluginkit -a "$(INSTALLED)"/Contents/PlugIns/*.appex
	@qlmanage -r >/dev/null 2>&1; qlmanage -r cache >/dev/null 2>&1
	@echo "All set! Select an .mdp file in Finder and press Space to see it."

uninstall:
	@if [ -d "$(INSTALLED)" ]; then \
		pluginkit -r "$(INSTALLED)"/Contents/PlugIns/*.appex 2>/dev/null || true; \
		$(LSREGISTER) -u "$(INSTALLED)" 2>/dev/null || true; \
		rm -rf "$(INSTALLED)"; \
		echo "MDP Quick Look has been removed. Thanks for trying it!"; \
	else echo "MDP Quick Look isn't installed in $(INSTALL_DIR), so there's nothing to remove."; fi
	@qlmanage -r >/dev/null 2>&1; qlmanage -r cache >/dev/null 2>&1

release:
	scripts/release.sh

project:
	xcodegen generate

render:
	@mkdir -p build
	swiftc -O Shared/MDPDocument.swift tools/mdprender/main.swift -o build/mdprender
	@echo "Usage: build/mdprender file.mdp out-dir [maxPixelSize]"

clean:
	rm -rf build "$(DERIVED)"
