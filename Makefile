.PHONY: build build-debug build-appstore release-assets run install test clean

build:
	@chmod +x scripts/bundle.sh
	@./scripts/bundle.sh direct release

build-debug:
	@chmod +x scripts/bundle.sh
	@./scripts/bundle.sh direct debug

build-appstore:
	@chmod +x scripts/bundle.sh
	@./scripts/bundle.sh appstore release

release-assets: build
	@chmod +x scripts/package-dmg.sh
	@./scripts/package-dmg.sh

run: build
	@pkill -x Clipo 2>/dev/null || true
	@open dist/direct/Clipo.app

install: build
	@pkill -x TinyClipboard 2>/dev/null || true
	@pkill -x Clipo 2>/dev/null || true
	@sleep 0.5
	@rm -rf /Applications/TinyClipboard.app /Applications/Clipo.app
	@cp -R dist/direct/Clipo.app /Applications/Clipo.app
	@touch /Applications/Clipo.app
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Clipo.app 2>/dev/null || true
	@echo "Installed to /Applications/Clipo.app"
	@open /Applications/Clipo.app

test:
	@swift run TinyClipboardCoreTests

clean:
	@rm -rf .build build dist
