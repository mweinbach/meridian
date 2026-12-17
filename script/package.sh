#!/usr/bin/env bash
# Build Meridian Studio.app with the engine command, the Metal player, the agent
# plugin and the guides inside, then archive it for install.sh.
#
#   script/package.sh              dist/Meridian-<version>-macos-arm64.tar.gz and .sha256
#   script/package.sh --app-only   dist/Meridian Studio.app
#
# MERIDIAN_SIGN_IDENTITY   "Developer ID Application: ..." (default: ad hoc)
# MERIDIAN_NOTARY_PROFILE  a notarytool keychain profile; needs the identity
# MERIDIAN_SKIP_RECIPES    set to 1 to skip running the skill recipes
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
app_only=false
case "${1:-}" in
    "") ;;
    --app-only) app_only=true ;;
    *) echo "usage: $0 [--app-only]" >&2; exit 2 ;;
esac
[[ "$(uname -s)" == Darwin ]] || { echo "Meridian Studio is packaged on macOS." >&2; exit 1; }
identity="${MERIDIAN_SIGN_IDENTITY:--}"
notary="${MERIDIAN_NOTARY_PROFILE:-}"
[[ -z "$notary" || "$identity" != - ]] || { echo "Set MERIDIAN_SIGN_IDENTITY to notarize." >&2; exit 2; }

for product in meridian meridian-metal meridian-studio; do
    swift build -c release --product "$product" >&2
done
bin="$(swift build -c release --show-bin-path)"
version="$("$bin/meridian" version | awk '{print $2}')"
for manifest in plugins/meridian/.claude-plugin/plugin.json plugins/meridian/.codex-plugin/plugin.json; do
    [[ "$(plutil -extract version raw "$manifest")" == "$version" ]] || {
        echo "$manifest does not match engine version $version" >&2
        exit 1
    }
done
# A recipe an agent copies must run on the engine it ships with.
if [[ "${MERIDIAN_SKIP_RECIPES:-}" != 1 ]]; then MERIDIAN_BIN="$bin/meridian" script/check-skills.sh >&2; fi

mkdir -p dist
stage="$(mktemp -d "$root/dist/.meridian.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
name="Meridian Studio"
contents="$stage/$name.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Resources/Agents" "$contents/Resources/Docs"
install -m 755 "$bin/meridian-studio" "$contents/MacOS/$name"
install -m 755 "$bin/meridian" "$bin/meridian-metal" "$contents/Helpers/"
strip -x "$contents/MacOS/$name" "$contents/Helpers/"* 2>/dev/null
cp -R .claude-plugin .agents plugins "$contents/Resources/Agents/"
cp Docs/*.md "$contents/Resources/Docs/"
find "$contents/Resources" -name .DS_Store -delete
cat >"$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>local.meridian.studio</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
options=(--force --sign "$identity")
if [[ "$identity" != - ]]; then options+=(--options runtime --timestamp); fi
codesign "${options[@]}" "$contents/Helpers/meridian" "$contents/Helpers/meridian-metal" 2>/dev/null
codesign "${options[@]}" "$stage/$name.app" 2>/dev/null
codesign --verify --strict --deep "$stage/$name.app"
if [[ -n "$notary" ]]; then
    ditto -c -k --keepParent "$stage/$name.app" "$stage/notarize.zip"
    xcrun notarytool submit "$stage/notarize.zip" --keychain-profile "$notary" --wait >&2
    xcrun stapler staple "$stage/$name.app" >&2
fi

if $app_only; then
    rm -rf "$root/dist/$name.app"
    mv "$stage/$name.app" "$root/dist/$name.app"
    echo "$root/dist/$name.app"
    exit 0
fi
archive="Meridian-$version-macos-$(uname -m).tar.gz"
# No resource forks or extended attributes, so the archive is the same everywhere.
COPYFILE_DISABLE=1 tar -C "$stage" --no-xattrs -czf "$root/dist/$archive" "$name.app"
(cd "$root/dist" && shasum -a 256 "$archive" > "$archive.sha256")
echo "$root/dist/$archive"
