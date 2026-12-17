#!/usr/bin/env bash
# Build a local, self-contained game or the native authoring app.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
product=meridian-metal
game=Breakwater
explicit_game=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --studio) product=meridian-studio ;;
        --stormwatch) game=Stormwatch; explicit_game=true ;;
        --breakwater) game=Breakwater; explicit_game=true ;;
        *) break ;;
    esac
    shift
done
name=$game
if [[ "$game" == Breakwater ]]; then
    identifier=local.meridian.breakwater
    scene="$root/Examples/Breakwater"
else
    identifier=local.meridian.stormwatch
    scene="$root/Examples/stormwatch.scene.json"
fi
args=()
if [[ "$product" == meridian-studio ]]; then
    name="Meridian Studio"
    identifier=local.meridian.studio
    if [[ "$explicit_game" == false && -f "$root/.meridian-link.json" ]]; then
        args=(--director)
    else
        args=(--scene "$scene" --director)
    fi
fi
mode=${1:-run}
case "$mode" in
    run|--debug|--logs|--telemetry|--verify|--build) ;;
    *) echo "usage: $0 [--studio] [--breakwater|--stormwatch] [run|--build|--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
app="$root/dist/$name.app"
executable="$app/Contents/MacOS/$name"
if [[ "$mode" == run && "$product" == meridian-metal ]]; then
    # Only our staged game may be relaunched. An editor can have unsaved work.
    pkill -f "^$executable( |$)" 2>/dev/null || true
fi
if [[ "$product" == meridian-studio ]]; then
    # Studio carries the engine command and the agent plugin, as a release does.
    MERIDIAN_SKIP_RECIPES=1 "$root/script/package.sh" --app-only >/dev/null
    stage="$(mktemp -d "$root/dist/.meridian.XXXXXXXX")"
    trap 'rm -rf "$stage"' EXIT
else
    swift build -c release -j 4 --product meridian-metal
    swift build -c release -j 4 --product meridian
    bin="$(swift build -c release --show-bin-path)"
    mkdir -p "$root/dist"
    stage="$(mktemp -d "$root/dist/.meridian.XXXXXXXX")"
    trap 'rm -rf "$stage"' EXIT
    contents="$stage/$name.app/Contents"
    mkdir -p "$contents/MacOS"
    install -m 755 "$bin/meridian-metal" "$contents/MacOS/$name"
    "$bin/meridian" bundle "$scene" "$contents/Resources"
    if [[ -f "$scene/CREDITS.md" ]]; then
        install -m 644 "$scene/CREDITS.md" "$contents/Resources/CREDITS.md"
    fi
    if [[ -f "$scene/Icon.png" ]]; then
        icon="$stage/AppIcon.iconset"
        mkdir "$icon"
        for size in 16 32 128 256 512; do
            sips -Z "$size" "$scene/Icon.png" --out "$icon/icon_${size}x${size}.png" >/dev/null
            sips -Z "$((size * 2))" "$scene/Icon.png" --out "$icon/icon_${size}x${size}@2x.png" >/dev/null
        done
        iconutil -c icns "$icon" -o "$contents/Resources/AppIcon.icns"
    fi
    cat >"$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>$identifier</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
    if [[ -f "$contents/Resources/AppIcon.icns" ]]; then
        plutil -insert CFBundleIconFile -string "AppIcon.icns" "$contents/Info.plist"
    fi
    codesign --force --sign - "$stage/$name.app"
    codesign --verify --strict "$stage/$name.app"
    if [[ -e "$app" ]]; then
        existing="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
        [[ "$existing" == "$identifier" ]] || { echo "Another app already exists at $app" >&2; exit 1; }
        mv "$app" "$stage/previous.app"
    fi
    if ! mv "$stage/$name.app" "$app"; then
        if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$app"; fi
        exit 1
    fi
fi
launch() {
    if [[ ${#args[@]} == 0 ]]; then /usr/bin/open -n "$app"
    else /usr/bin/open -n "$app" --args "${args[@]}"; fi
}
case "$mode" in
    run) launch ;;
    --build) echo "$app" ;;
    --debug) lldb -- "$executable" "${args[@]+"${args[@]}"}" ;;
    --logs) launch; /usr/bin/log stream --info --style compact --predicate "process == \"$name\"" ;;
    --telemetry) launch; /usr/bin/log stream --info --style compact --predicate "subsystem == \"$identifier\"" ;;
    --verify)
        # Hidden capture exercises the actual bundle without taking keyboard focus.
        cd "$stage"
        if [[ "$product" == meridian-metal ]]; then
            /usr/bin/open -gnW "$app" --args --ticks 222 --capture "$stage/frame.png" --size 960x540
        else
            /usr/bin/open -gnW "$app" --args "${args[@]}" --smoke "$stage/frame.png"
        fi
        test -s "$stage/frame.png"
        echo "Verified $app"
        ;;
esac
