#!/usr/bin/env bash
# Publishes a new Bassotto release on GitHub, which the in-app updater then offers.
#   ./scripts/release.sh 0.3.0
#   NOTES="Fresh tricks" ./scripts/release.sh 0.3.0     (custom release notes)
#
# Steps: checks → bump version in the plists → public build (no personal content)
# → verify signature + no Personal.json → zip + sha256 + dmg → commit "Release X",
# tag vX, push → gh release create with Bassotto.zip, Bassotto.zip.sha256, Bassotto.dmg.
# The app updates itself only from builds signed by the same Apple team, so a
# real "Apple Development" (or Developer ID) certificate is required.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/Bassotto.app"
ZIP="$BUILD/Bassotto.zip"
DMG="$BUILD/Bassotto.dmg"
APP_PLIST="$ROOT/Support/App/Info.plist"
WIDGET_PLIST="$ROOT/Support/Widget/Info.plist"
PB=/usr/libexec/PlistBuddy

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

# Is $1 > $2? Numeric dotted compare, "v" prefix allowed.
version_gt() {
  local IFS=. i
  local -a a b
  read -r -a a <<< "${1#v}"
  read -r -a b <<< "${2#v}"
  for (( i = 0; i < ${#a[@]} || i < ${#b[@]}; i++ )); do
    local x=$(( 10#${a[i]:-0} )) y=$(( 10#${b[i]:-0} ))
    (( x > y )) && return 0
    (( x < y )) && return 1
  done
  return 1
}

cd "$ROOT"

# ---------------------------------------------------------------- 1. checks
VERSION="${1:-}"
VERSION="${VERSION#v}"
[[ -n "$VERSION" ]] || die "usage: $0 <version>   e.g. $0 0.3.0"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || die "version must look like 1.2 or 1.2.3 (got '$VERSION')"
TAG="v$VERSION"

step "Checking"
[[ -z "$(git status --porcelain)" ]] || die "working tree has uncommitted changes; commit or stash them first"
[[ "$(git rev-parse --abbrev-ref HEAD)" == "main" ]] || die "releases are made from main (git switch main && git pull)"
git fetch -q origin main || die "couldn't reach origin"
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main isn't in sync with GitHub; run git pull (or push) first"
CURRENT="$($PB -c "Print :CFBundleShortVersionString" "$APP_PLIST")"
BUILD_NUM="$($PB -c "Print :CFBundleVersion" "$APP_PLIST")"
[[ "$BUILD_NUM" =~ ^[0-9]+$ ]] || die "CFBundleVersion '$BUILD_NUM' is not a whole number"
version_gt "$VERSION" "$CURRENT" || die "$VERSION is not newer than the current $CURRENT"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists locally"
command -v gh >/dev/null || die "the GitHub CLI (gh) is not installed"
gh auth status >/dev/null 2>&1 || die "gh is not logged in; run: gh auth login"
git fetch -q --tags origin || die "couldn't reach origin"
[[ -z "$(git ls-remote --tags origin "refs/tags/$TAG")" ]] || die "tag $TAG already exists on origin"
NEW_BUILD=$(( BUILD_NUM + 1 ))
PREV_TAG="$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)"
echo "  $CURRENT (build $BUILD_NUM) -> $VERSION (build $NEW_BUILD)"

# If anything fails before the release commit, put the plists back.
COMMITTED=0
restore() {
  if [[ $COMMITTED == 0 ]]; then
    git checkout -q -- "$APP_PLIST" "$WIDGET_PLIST" 2>/dev/null || true
  fi
}
trap restore EXIT

# ------------------------------------------------------------- 2. version
step "Setting version $VERSION ($NEW_BUILD)"
for PLIST in "$APP_PLIST" "$WIDGET_PLIST"; do
  [[ -f "$PLIST" ]] || continue
  $PB -c "Print :CFBundleShortVersionString" "$PLIST" >/dev/null 2>&1 \
    && $PB -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
  $PB -c "Print :CFBundleVersion" "$PLIST" >/dev/null 2>&1 \
    && $PB -c "Set :CFBundleVersion $NEW_BUILD" "$PLIST"
done

# --------------------------------------------------------------- 3. build
step "Building the public app (no personal content)"
rm -rf "$APP" "$ZIP" "$ZIP.sha256" "$DMG"
BASSOTTO_PUBLIC=1 "$ROOT/scripts/bundle.sh"
[[ -d "$APP" ]] || die "$APP was not built"

[[ ! -e "$APP/Contents/Resources/Personal.json" ]] \
  || die "Personal.json ended up in the build; refusing to publish personal content"
SIGN_INFO="$(codesign -dv "$APP" 2>&1)"
TEAM="$(sed -n 's/^TeamIdentifier=//p' <<< "$SIGN_INFO")"
[[ -n "$TEAM" && "$TEAM" != "not set" ]] \
  || die "the app is signed ad-hoc; the updater only trusts builds signed by your team (install an Apple Development certificate)"
BUILT_VERSION="$($PB -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
[[ "$BUILT_VERSION" == "$VERSION" ]] || die "built app reports $BUILT_VERSION, expected $VERSION"
codesign --verify --deep --strict "$APP" || die "signature check failed"
echo "  signed by team $TEAM"

# ------------------------------------------------------------- 4. package
step "Packaging"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd "$BUILD" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
# make-dmg.sh only rebuilds when build/Bassotto.app is missing; it exists, so the DMG
# wraps this public build. BASSOTTO_PUBLIC is passed anyway in case it ever rebuilds.
BASSOTTO_PUBLIC=1 "$ROOT/scripts/make-dmg.sh"
[[ -f "$DMG" ]] || die "$DMG was not built"

# Double-check the DMG's copy: no personal content, same team.
MNT="$(mktemp -d "${TMPDIR:-/tmp}/bassotto-dmg.XXXXXX")"
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -mountpoint "$MNT" -quiet
DMG_OK=1
[[ -e "$MNT/Bassotto.app/Contents/Resources/Personal.json" ]] && DMG_OK=0
[[ "$(codesign -dv "$MNT/Bassotto.app" 2>&1 | sed -n 's/^TeamIdentifier=//p')" == "$TEAM" ]] || DMG_OK=0
hdiutil detach "$MNT" -quiet || hdiutil detach "$MNT" -force -quiet
rmdir "$MNT" 2>/dev/null || true
[[ $DMG_OK == 1 ]] || die "the DMG's app has personal content or a different signature"

# --------------------------------------------------------------- 5. notes
if [[ -n "${NOTES:-}" ]]; then
  RELEASE_NOTES="$NOTES"
elif [[ -n "$PREV_TAG" ]]; then
  RELEASE_NOTES="$(git log --no-merges --format='- %s' "$PREV_TAG..HEAD")"
else
  RELEASE_NOTES="$(git log --no-merges --format='- %s' -n 20 HEAD)"
fi
[[ -n "$RELEASE_NOTES" ]] || RELEASE_NOTES="Bassotto $VERSION"

# ------------------------------------------------------- 6. commit + push
step "Committing, tagging and pushing $TAG"
git add "$APP_PLIST"
git diff --quiet -- "$WIDGET_PLIST" || git add "$WIDGET_PLIST"
git commit -q -m "Release $VERSION"
COMMITTED=1
git tag -a "$TAG" -m "Bassotto $VERSION"
git push origin HEAD
git push origin "$TAG"

# --------------------------------------------------------- 7. GitHub release
step "Creating the GitHub release"
RELEASE_URL="$(gh release create "$TAG" "$ZIP" "$ZIP.sha256" "$DMG" \
  --title "Bassotto $VERSION" --notes "$RELEASE_NOTES")"

trap - EXIT
cat <<EOF

Bassotto $VERSION is out.
  Release:  $RELEASE_URL
  Assets:   Bassotto.zip ($(du -h "$ZIP" | cut -f1 | tr -d ' ')), Bassotto.zip.sha256, Bassotto.dmg ($(du -h "$DMG" | cut -f1 | tr -d ' '))
  Signed:   team $TEAM, build $NEW_BUILD
  Installed copies will offer the update within 6 hours (or at next launch).
EOF
