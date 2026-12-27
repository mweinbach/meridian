#!/usr/bin/env bash
# Build Meridian Studio.app with the engine command, the Metal player, the agent
# plugin and the guides inside, then archive it for install.sh.
#
#   script/package.sh              dist/Meridian-<version>-macos-arm64.tar.gz and .sha256
#   script/package.sh --app-only   dist/Meridian Studio.app
#
# MERIDIAN_SIGN_IDENTITY   "Developer ID Application: ..." (default: ad hoc)
# MERIDIAN_NOTARY_PROFILE  a notarytool keychain profile; needs the identity
# MERIDIAN_NOTARY_KEY      or an App Store Connect API key file, with
#                          MERIDIAN_NOTARY_KEY_ID and MERIDIAN_NOTARY_ISSUER
# MERIDIAN_SKIP_RECIPES    set to 1 to skip running the skill recipes
# MERIDIAN_BIN_DIR         use products already built by the release job
# MERIDIAN_DIST_DIR        write the local preflight to a temporary directory
set -euo pipefail
cd "$(dirname "$0")/.."
dist="$PWD/dist"
app_only=false
case "${1:-}" in
    "") dist="${MERIDIAN_DIST_DIR:-$dist}" ;;
    --app-only) app_only=true ;;
    *) echo "usage: $0 [--app-only]" >&2; exit 2 ;;
esac
[[ "$(uname -s)" == Darwin ]] || { echo "Meridian Studio is packaged on macOS." >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || { echo "The package needs an Apple silicon Mac." >&2; exit 1; }
identity="${MERIDIAN_SIGN_IDENTITY:--}"
notary=()
if [[ -n "${MERIDIAN_NOTARY_KEY:-}" ]]; then
    notary=(--key "$MERIDIAN_NOTARY_KEY" --key-id "${MERIDIAN_NOTARY_KEY_ID:?}" --issuer "${MERIDIAN_NOTARY_ISSUER:?}")
elif [[ -n "${MERIDIAN_NOTARY_PROFILE:-}" ]]; then
    notary=(--keychain-profile "$MERIDIAN_NOTARY_PROFILE")
fi
[[ ${#notary[@]} -eq 0 || "$identity" != - ]] || { echo "Set MERIDIAN_SIGN_IDENTITY to notarize." >&2; exit 2; }

bin="${MERIDIAN_BIN_DIR:-}"
if [[ -z "$bin" ]]; then
    for product in meridian meridian-metal meridian-studio; do
        swift build -c release -j 3 --product "$product" >&2
    done
    bin="$(swift build -c release --show-bin-path)"
fi
for product in meridian meridian-metal meridian-studio; do
    lipo "$bin/$product" -verify_arch arm64 || { echo "Missing arm64 product: $bin/$product" >&2; exit 1; }
done
version="$("$bin/meridian" version)"
[[ "$version" =~ ^meridian\ [0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Unexpected engine version: $version" >&2; exit 1; }
version="${version#meridian }"
for product in meridian-metal meridian-studio; do
    [[ "$("$bin/$product" --version)" == "$product $version" ]] || {
        echo "$product does not match engine version $version" >&2
        exit 1
    }
done
for manifest in plugins/meridian/.claude-plugin/plugin.json plugins/meridian/.codex-plugin/plugin.json; do
    [[ "$(plutil -extract name raw "$manifest")" == meridian && "$(plutil -extract version raw "$manifest")" == "$version" ]] || {
        echo "$manifest does not match engine version $version" >&2
        exit 1
    }
done
# A recipe an agent copies must run on the engine it ships with.
if [[ "${MERIDIAN_SKIP_RECIPES:-}" != 1 ]]; then MERIDIAN_BIN="$bin/meridian" script/check-skills.sh >&2; fi

mkdir -p "$dist"
stage="$(mktemp -d "$dist/.meridian.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
name="Meridian Studio"
contents="$stage/$name.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Resources/Agents" "$contents/Resources/Docs"
install -m 755 "$bin/meridian-studio" "$contents/MacOS/$name"
install -m 755 "$bin/meridian" "$bin/meridian-metal" "$contents/Helpers/"
strip -x "$contents/MacOS/$name" "$contents/Helpers/"*
cp -R .claude-plugin .agents plugins "$contents/Resources/Agents/"
cp Docs/*.md "$contents/Resources/Docs/"
# Ship small self-contained examples. Their outputs belong in the user's workspace.
mkdir "$contents/Resources/Examples"
cp Examples/{smoke,KeyedColliders,GeometryNodes}.jsonl "$contents/Resources/Examples/"
cp LICENSE "$contents/Resources/"
cp Sources/CUFBX/LICENSE "$contents/Resources/ufbx-LICENSE"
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
  <key>NSHumanReadableCopyright</key><string>$(sed -n 's/^Copyright (c)/©/p' LICENSE). MIT License.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
options=(--force --sign "$identity")
if [[ "$identity" != - ]]; then options+=(--options runtime --timestamp); fi
codesign "${options[@]}" "$contents/Helpers/meridian" "$contents/Helpers/meridian-metal"
codesign "${options[@]}" "$stage/$name.app"
codesign --verify --strict --deep "$stage/$name.app"
if [[ ${#notary[@]} -gt 0 ]]; then
    ditto -c -k --keepParent "$stage/$name.app" "$stage/notarize.zip"
    xcrun notarytool submit "$stage/notarize.zip" "${notary[@]}" --wait --output-format json > "$stage/notary.json" || true
    if [[ "$(plutil -extract status raw "$stage/notary.json" 2>/dev/null)" != Accepted ]]; then
        cat "$stage/notary.json" >&2
        id="$(plutil -extract id raw "$stage/notary.json" 2>/dev/null)" && xcrun notarytool log "$id" "${notary[@]}" >&2
        echo "Apple did not notarize the app." >&2
        exit 1
    fi
    xcrun stapler staple "$stage/$name.app" >&2
    xcrun stapler validate "$stage/$name.app" >&2
fi

if $app_only; then
    rm -rf "$dist/$name.app"
    mv "$stage/$name.app" "$dist/$name.app"
    echo "$dist/$name.app"
    exit 0
fi
archive="Meridian-$version-macos-arm64.tar.gz"
COPYFILE_DISABLE=1 tar -C "$stage" --no-xattrs -czf "$stage/$archive" "$name.app"
(cd "$stage" && shasum -a 256 "$archive" > "$archive.sha256")
mv "$stage/$archive" "$stage/$archive.sha256" "$dist/"
echo "$dist/$archive"
