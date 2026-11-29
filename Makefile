.PHONY: build run clean icon dmg release

# Build Bassotto.app into build/ (Command Line Tools only, no Xcode).
build:
	./scripts/bundle.sh

# Build, install to /Applications and launch.
run:
	./scripts/bundle.sh --install

# Build, then package a drag-to-Applications disk image: build/Bassotto.dmg.
dmg:
	./scripts/bundle.sh
	./scripts/make-dmg.sh

# Publish a new version on GitHub (public build, no personal content); the app updates itself.
#   make release VERSION=0.3.0
release:
	@test -n "$(VERSION)" || (echo "Usage: make release VERSION=0.3.0" && exit 1)
	./scripts/release.sh $(VERSION)

# Regenerate Support/App/AppIcon.icns from Support/App/AppIcon-source.png.
icon:
	mkdir -p .build/AppIcon.iconset
	for s in 16 32 128 256 512; do \
	  sips -z $$s $$s Support/App/AppIcon-source.png --out .build/AppIcon.iconset/icon_$${s}x$${s}.png >/dev/null; \
	  sips -z $$((s*2)) $$((s*2)) Support/App/AppIcon-source.png --out .build/AppIcon.iconset/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	iconutil -c icns .build/AppIcon.iconset -o Support/App/AppIcon.icns

clean:
	rm -rf .build build
