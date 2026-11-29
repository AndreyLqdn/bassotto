.PHONY: build run clean icon dmg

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
