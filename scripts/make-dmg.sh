#!/usr/bin/env bash
# Packs build/Bassotto.app into a drag-to-install disk image: build/Bassotto.dmg
#   ./scripts/make-dmg.sh
# Window: cream background with an arrow, app icon on the left, Applications on the
# right, 128 pt icons, no toolbar. The layout is written by Finder (AppleScript); if
# Automation access to Finder is denied, the DMG is still built, just unstyled.
# Safe to re-run: everything temporary lives in build/ and old mounts are detached.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/Bassotto.app"
VOLNAME="Bassotto"
WORK="$BUILD/dmg"                 # scratch space, always inside build/
STAGE="$WORK/stage"
RW_DMG="$WORK/Bassotto-rw.dmg"
OUT="$BUILD/Bassotto.dmg"
WIN_W=640 WIN_H=400

cd "$ROOT"
[[ -d "$APP" ]] || "$ROOT/scripts/bundle.sh"
[[ -d "$APP" ]] || { echo "error: $APP missing" >&2; exit 1; }

# Detach anything left over from a previous run (a mounted "Bassotto" volume or our images).
detach_old() {
  local dev
  while read -r dev; do
    [[ -n "$dev" ]] && hdiutil detach "$dev" -force -quiet 2>/dev/null || true
  done < <(hdiutil info | awk -v rw="$RW_DMG" -v out="$OUT" '
    /^image-path/ { img = substr($0, index($0, ":") + 2) }
    /^\/dev\/disk[0-9]+[ \t]/ && (img == rw || img == out) { print $1; img = "" }')
  shopt -s nullglob
  local mp
  for mp in "/Volumes/$VOLNAME" "/Volumes/$VOLNAME "[0-9]*; do
    hdiutil detach "$mp" -force -quiet 2>/dev/null || true
  done
  shopt -u nullglob
}
detach_old

# Fresh scratch directory (only ever inside build/).
case "$WORK" in "$BUILD"/*) rm -rf "$WORK" ;; *) echo "refusing to clean $WORK" >&2; exit 1 ;; esac
mkdir -p "$STAGE/.background"

# 1. Background: @1x + @2x PNGs, merged into one HiDPI TIFF.
swift "$ROOT/scripts/dmg-background.swift" "$WORK/background.png" "$WORK/background@2x.png"
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$STAGE/.background/background.tiff" >/dev/null 2>&1

# 2. Stage the volume contents.
ditto "$APP" "$STAGE/Bassotto.app"
ln -s /Applications "$STAGE/Applications"

# 3. Writable image, sized to the contents plus headroom.
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 20 ))
hdiutil create -quiet -ov -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ \
  -format UDRW -size "${SIZE_MB}m" "$RW_DMG"

ATTACH="$(hdiutil attach "$RW_DMG" -readwrite -noverify -noautoopen)"
DEV="$(echo "$ATTACH" | awk '/^\/dev\// { print $1; exit }')"
MNT="$(echo "$ATTACH" | awk -F'\t' '/Apple_HFS/ { gsub(/^[ \t]+|[ \t]+$/, "", $NF); print $NF }')"
[[ -d "$MNT" ]] || { echo "error: could not mount $RW_DMG" >&2; exit 1; }
cleanup() { hdiutil detach "$DEV" -force -quiet 2>/dev/null || true; }
trap cleanup EXIT

# 4. Finder layout. The window bounds include the ~28 pt title bar.
STYLED=1
DISK_NAME="$(basename "$MNT")"
if ! osascript <<EOF >/dev/null 2>"$WORK/finder.log"
with timeout of 60 seconds
  tell application "Finder"
    tell disk "$DISK_NAME"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {200, 120, $((200 + WIN_W)), $((120 + WIN_H + 28))}
      set opts to the icon view options of container window
      set arrangement of opts to not arranged
      set icon size of opts to 128
      set text size of opts to 13
      set shows item info of opts to false
      set shows icon preview of opts to true
      set background picture of opts to file ".background:background.tiff"
      set position of item "Bassotto.app" of container window to {160, 190}
      set position of item "Applications" of container window to {480, 190}
      update without registering applications
      delay 1
      close
      open
      delay 1
      close
    end tell
  end tell
end timeout
EOF
then
  STYLED=0
  echo "warning: Finder styling skipped ($(tr '\n' ' ' < "$WORK/finder.log"))" >&2
  echo "         Allow Terminal → Finder in System Settings › Privacy & Security › Automation, then re-run." >&2
fi

# Give Finder a moment to flush .DS_Store, then seal the volume.
if [[ $STYLED == 1 ]]; then
  for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -f "$MNT/.DS_Store" ]] && break; sleep 0.5; done
fi

# 5. Volume icon + the "has custom icon" flag on the volume root. Done after the Finder
#    pass (and not via -srcfolder), because both of those drop .VolumeIcon.icns.
cp "$ROOT/Support/App/AppIcon.icns" "$MNT/.VolumeIcon.icns"
SetFile -a C "$MNT" 2>/dev/null || \
  xattr -wx com.apple.FinderInfo "0000000000000000040000000000000000000000000000000000000000000000" "$MNT"
chmod -Rf go-w "$MNT" 2>/dev/null || true
sync
hdiutil detach "$DEV" -quiet || hdiutil detach "$DEV" -force -quiet
trap - EXIT

# 6. Compressed, read-only final image.
hdiutil convert -quiet -ov "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUT"
rm -f "$RW_DMG"

echo "Built $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' ')$([[ $STYLED == 1 ]] && echo ', styled' || echo ', unstyled'))"
