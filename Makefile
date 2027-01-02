# Radian is Apple silicon only.
TARGET := arm64-apple-macos27.0
CFLAGS := -target $(TARGET) -fobjc-arc -O2 -Wall -Wextra -Wno-unused-parameter -Isrc/dylib -Ibuild
SWIFTFLAGS := -target $(TARGET) -swift-version 5 -O -wmo -parse-as-library -module-name RadianTweaks
FRAMEWORKS := -framework AppKit -framework ApplicationServices -framework QuartzCore -framework Security -framework ScreenTime -framework WebKit
# Where releases come from: the GitHub repo this was cloned from.
REPO := $(shell git remote get-url origin 2>/dev/null | sed -nE 's,.*github\.com[:/]([^/]+/[^/]+)$$,\1,p' | sed 's/\.git$$//')
HEADERS := $(shell find src -name '*.h')
SWIFT := $(shell find src/dylib -name '*.swift') build/IntentWeights.swift
# Inspect.m drives Radian for scripts/inspect, Background.m keeps it out of the way, and Preferences.m keeps your
# preferences as they are. Only the test copy gets them.
DYLIB := $(shell find src/dylib -name '*.m' ! -name Inspect.m ! -name Background.m ! -name Preferences.m)
OBJS := $(DYLIB:src/dylib/%.m=build/obj/%.o) build/swift.o
# Scripts for web pages go into the binaries as they are.
PASSKEYS_PAGE := src/dylib/Patches/Passkeys/page.js
PASSWORDS_PAGE := src/dylib/Patches/Passwords/page.js
SEARCH_PAGE := src/dylib/Patches/SearchRouter/submit.js
PAGES := $(PASSKEYS_PAGE) $(PASSWORDS_PAGE) $(SEARCH_PAGE)
FACES := $(wildcard src/dylib/Settings/Contributors/*.jpg)
ICONS := src/dylib/Patches/IconPicker
ICON_DATA := build/icons.bin $(ICONS)/LICENSE.txt
embed = -Xlinker -sectcreate -Xlinker __TEXT -Xlinker $1 -Xlinker $2
LINK := swiftc -target $(TARGET) -emit-library $(FRAMEWORKS) -Xlinker -install_name -Xlinker @rpath/RadianTweaks.dylib \
	$(call embed,__passkeys_js,$(PASSKEYS_PAGE)) $(call embed,__passwords_js,$(PASSWORDS_PAGE)) $(call embed,__apple_pw,build/apple-passwords) $(call embed,__search_js,$(SEARCH_PAGE)) $(foreach face,$(FACES),$(call embed,__by_$(basename $(notdir $(face))),$(face))) \
	$(call embed,__doo_icons,build/icons.bin) $(call embed,__doo_license,$(ICONS)/LICENSE.txt)

all: build/radian build/radianpatch build/safari-passkey build/RadianTweaks.dylib build/patches.json

build/icons.bin: scripts/pack-icons.swift $(ICONS)/stroke.json $(ICONS)/groups.json
	@mkdir -p build
	swift $< $(ICONS) $@

build/RadianTweaks.dylib: $(OBJS) $(PAGES) $(FACES) $(ICON_DATA) build/apple-passwords
	$(LINK) -o $@ $(OBJS)

# Also writes the header the Objective-C files use to reach the Swift ones.
build/swift.o: $(SWIFT) $(HEADERS) src/dylib/Swift.h Makefile
	@mkdir -p build
	swiftc $(SWIFTFLAGS) -import-objc-header src/dylib/Swift.h -Xcc -Isrc/dylib \
		-emit-objc-header-path build/RadianTweaks-Swift.h -emit-module-path build/RadianTweaks.swiftmodule -emit-object -o $@ $(SWIFT)

build/obj/%.o: src/dylib/%.m build/swift.o
	@mkdir -p $(@D)
	clang $(CFLAGS) -c -o $@ $<

# The add-on writes the list of tweaks and exits as it loads, so radianpatch never runs.
build/patches.json: build/RadianTweaks.dylib build/radianpatch
	RADIANTWEAKS_MANIFEST=$@ DYLD_INSERT_LIBRARIES=$< build/radianpatch

build/radianpatch: $(wildcard src/radianpatch/*) Makefile
	@mkdir -p build
	clang $(CFLAGS) -DRT_REPO='"$(REPO)"' -framework AppKit -o $@ $(filter %.m,$^)

# macOS asks people to let this one control Safari, so it's signed for that, and nothing can be loaded into it.
build/safari-passkey: $(wildcard src/passkey/*) Makefile
	@mkdir -p build
	swiftc -target $(TARGET) -swift-version 5 -O $(call embed,__safari_js,src/passkey/safari.js) -o $@ src/passkey/main.swift
	codesign --force --sign - --identifier com.radiantweaks.safari-passkey --options runtime --entitlements src/passkey/entitlements.plist $@

# Runs a browser that Apple has approved in the background, and passes messages between Radian and Apple's helper.
build/apple-passwords: $(wildcard src/passwords/* src/passwords/extension/*) Makefile
	@mkdir -p build
	swiftc -target $(TARGET) -swift-version 5 -O \
		$(call embed,__manifest_json,src/passwords/extension/manifest.json) $(call embed,__firefox_json,src/passwords/extension/firefox.json) \
		$(call embed,__background_js,src/passwords/extension/background.js) \
		$(call embed,__apple_js,src/passwords/extension/apple.js) \
		-o $@ $(wildcard src/passwords/*.swift)
	codesign --force --sign - --identifier com.radiantweaks.apple-passwords --options runtime $@

# The radian command, with the version of RadianTweaks.
BUN := build/bun/bun-1.4.5
build/radian: $(shell find radian-cli -type f ! -name '*.md') | $(BUN)
	radian-cli/scripts/build $(abspath $(BUN)) $(abspath build) $(or $(patsubst v%,%,$(RADIANTWEAKS_VERSION)),0.0.0)

$(BUN):
	scripts/get-bun

# Everything that runs without Radian.
check: check-search-router check-ask-page check-patches check-passwords check-liquid-swipe check-search-shortcuts check-cli check-safe-mode check-install check-setup check-releases check-check-radian check-update-radian

build/IntentWeights.swift: scripts/search-intent.tsv scripts/search-context.tsv scripts/train-search.swift src/dylib/Patches/SearchRouter/Intent.swift
	@mkdir -p build
	swiftc -O -D TRAINING -parse-as-library -o build/train-search $(filter %.swift,$^)
	build/train-search $(filter %.tsv,$^) > $@.tmp && mv $@.tmp $@

check-search-router: build/search-router-test $(BUN)
	@$<
	@$(BUN) tests/search-router.cjs

build/search-router-test: tests/search-router.swift build/IntentWeights.swift $(wildcard src/dylib/Patches/SearchRouter/*.swift)
	@mkdir -p build
	swiftc -target $(TARGET) -parse-as-library -o $@ $^

check-ask-page: build/find-bar-test build/page-answer-test
	@build/find-bar-test
	@build/page-answer-test

build/page-answer-test: tests/page-answer.swift src/dylib/Patches/AskPage/PageAnswer.swift
	@mkdir -p build
	swiftc -target $(TARGET) -parse-as-library -o $@ $^

build/find-bar-test: tests/find-bar.swift tests/find-page.m src/dylib/StdPatch/Tabs.swift src/dylib/StdPatch/Motion.swift $(wildcard src/dylib/Patches/AskPage/*.swift) src/dylib/Patches/AskPage/AskPage.h
	@mkdir -p build
	clang $(CFLAGS) -c tests/find-page.m -o build/find-page.o
	swiftc -target $(TARGET) -parse-as-library -import-objc-header $(filter %.h,$^) -o $@ $(filter %.swift,$^) build/find-page.o

check-patches: build/patches.json
	@scripts/check-patches

check-passwords: build/apple-passwords $(BUN)
	@tests/passwords-check.sh

check-liquid-swipe: build/liquid-swipe
	@$<

build/liquid-swipe: tests/liquid-swipe.swift src/dylib/Patches/LiquidSwipeNavigation/Drop.swift
	@mkdir -p build
	swiftc -target $(TARGET) -parse-as-library -o $@ $^

check-search-shortcuts: build/search-shortcuts
	@$<

build/search-shortcuts: tests/search-shortcuts.swift src/dylib/Patches/SearchAliases/Shortcuts.swift
	@mkdir -p build
	swiftc -target $(TARGET) -parse-as-library -o $@ $^

check-cli:
	@cargo test --quiet --manifest-path cli/Cargo.toml

check-safe-mode: build/safe-mode
	@$<

check-install check-setup check-releases check-check-radian check-update-radian: check-%: build/radianpatch
	@tests/radianpatch.sh $*

build/safe-mode: tests/safe-mode.m src/dylib/SafeMode/SafeMode.m $(HEADERS)
	clang $(CFLAGS) -framework AppKit -o $@ $(filter %.m,$^)

# Every tweak in every pair, in a separate copy of Radian, and an update with Radian's own installer.
test: all build/Inspect.dylib
	./test.sh
	tests/command-line.sh
	tests/passkeys.sh
	tests/passwords.sh
	tests/update.sh

# The add-on with those three, for tests.
build/Inspect.dylib: $(OBJS) build/obj/DevTools/Inspect.o build/obj/DevTools/Background.o build/obj/DevTools/Preferences.o $(PAGES) $(FACES) $(ICON_DATA) build/apple-passwords
	$(LINK) -o $@ $(filter %.o,$^)

# make patch NAME=HideFooButton
patch:
	@scripts/new-patch $(NAME)

clean:
	rm -rf build cli/target

.PHONY: all test patch check check-search-router check-ask-page check-patches check-passwords check-liquid-swipe check-search-shortcuts check-cli check-safe-mode check-install check-setup check-releases check-check-radian check-update-radian clean
