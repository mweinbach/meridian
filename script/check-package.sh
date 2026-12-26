#!/usr/bin/env bash
# Exercise the real archive and installer without opening a window or connecting agents.
# With no archive, produce an ad hoc package and discard it after the check.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "check-package: $*" >&2; exit 1; }
release=false
if [[ "${1:-}" == --release ]]; then release=true; shift; fi
if [[ $# -eq 0 ]] && ! $release; then
    unset MERIDIAN_SIGN_IDENTITY MERIDIAN_NOTARY_KEY MERIDIAN_NOTARY_PROFILE
    archive="$(MERIDIAN_DIST_DIR="$work/dist" MERIDIAN_SKIP_RECIPES=1 "$root/script/package.sh")"
elif [[ $# -eq 1 ]]; then
    archive="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
else
    fail "usage: $0 [--release] [Meridian-<version>-macos-arm64.tar.gz]"
fi
file="$(basename "$archive")"
[[ "$file" =~ ^Meridian-([0-9]+\.[0-9]+\.[0-9]+)-macos-arm64\.tar\.gz$ ]] || fail "unexpected archive name: $file"
version="${BASH_REMATCH[1]}"
[[ -f "$archive" && -f "$archive.sha256" ]] || fail "expected $file and $file.sha256"

# Run outside the checkout so the command cannot fall back to source resources.
export HOME="$work/Test Home" TMPDIR="$work/tmp" PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export XDG_CONFIG_HOME="$HOME/.config" MERIDIAN_DOWNLOAD_BASE="file://${work// /%20}/releases"
unset MERIDIAN_VERSION MERIDIAN_BIN MERIDIAN_APP_DIR
apps="$HOME/Test Applications"
app="$apps/Meridian Studio.app"
contents="$app/Contents"
launcher="$HOME/.local/bin/meridian"
installer="$root/install.sh"
mkdir -p "$HOME" "$TMPDIR" "$work/Workspace"
cd "$work/Workspace"
"$installer" --archive "$archive" --app-dir "$apps"
codesign --verify --strict --deep "$app"
if $release; then
    xcrun stapler validate "$app"
    codesign --verify --strict --deep -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13]' "$app"
    spctl --assess --type execute -vv "$app"
fi
[[ -L "$launcher" && "$launcher" -ef "$contents/Helpers/meridian" ]] || fail "wrong CLI link"
[[ "$("$launcher" version)" == "meridian $version" ]] || fail "CLI version differs from archive"
studio="$(plutil -extract CFBundleExecutable raw "$contents/Info.plist")"
[[ "$studio" == 'Meridian Studio' ]] || fail "wrong CFBundleExecutable"
"$contents/MacOS/$studio" --help > "$work/studio"
grep -q '^Usage: meridian-studio ' "$work/studio" || fail "wrong Studio executable"
"$contents/Helpers/meridian-metal" --help > "$work/player"
grep -q '^Usage: meridian-metal ' "$work/player" || fail "wrong Metal player"
cat > readback.jsonl <<'JSON'
{"op":"reset","terrain":false,"seed":7}
{"op":"put","name":"beacon","mesh":"sphere","position":[0,0,-5]}
{"op":"save","path":"readback.scene.json"}
{"op":"reset","terrain":false}
{"op":"assert","path":"/entityCount","equals":0}
{"op":"load","path":"readback.scene.json"}
{"op":"assert","path":"/entities/beacon/position/2","min":-5.001,"max":-4.999}
JSON
"$launcher" run readback.jsonl > "$work/scene-log"
"$launcher" docs Installation | cmp - "$root/Docs/Installation.md"
resources="$contents/Resources"
cmp "$root/LICENSE" "$resources/LICENSE"
cmp "$root/Sources/CUFBX/LICENSE" "$resources/ufbx-LICENSE"
for folder in .claude-plugin .agents plugins; do
    diff -rq -x .DS_Store "$root/$folder" "$resources/Agents/$folder"
done
for guide in "$root"/Docs/*.md; do
    cmp "$guide" "$resources/Docs/$(basename "$guide")"
done
plugin="$resources/Agents/plugins/meridian"
[[ -s "$plugin/skills/meridian/SKILL.md" ]] || fail "missing core skill"
for manifest in "$plugin"/.{claude,codex}-plugin/plugin.json; do
    [[ "$(plutil -extract version raw "$manifest")" == "$version" ]] || fail "wrong version in $manifest"
done

# Start the bundled server exactly as the plugin does, without invoking any agent.
server="$plugin/.mcp.json"
"$(plutil -extract mcpServers.meridian.command raw "$server")" \
    "$(plutil -extract mcpServers.meridian.args.0 raw "$server")" \
    "$(plutil -extract mcpServers.meridian.args.1 raw "$server")" > "$work/replies" <<'JSON'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"preflight","version":"1"}}}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
JSON
head -1 "$work/replies" > "$work/hello.json"
tail -1 "$work/replies" > "$work/tools.json"
[[ "$(plutil -extract result.serverInfo.version raw "$work/hello.json")" == "$version" ]] || fail "wrong MCP engine"
first_tool="$(plutil -extract result.tools.0.name raw "$work/tools.json")" || fail "MCP returned no tools"
[[ -n "$first_tool" ]] || fail "empty MCP tool name"
echo "Verified Studio and player entry points, scene readback, guides, plugin, skills and MCP tools for $version."

# Exercise the download and upgrade path with a local release and a bad sidecar first.
feed="$work/releases/download/v$version"
mkdir -p "$feed"
ln -s "$archive" "$feed/$file"
previous="$(stat -f %i "$app")"
if "$installer" --archive "$feed/$file" --app-dir "$apps" > "$work/log" 2>&1; then fail "accepted a missing sidecar"; fi
echo "wrong file" > "$feed/$file.sha256"
if "$installer" --version "$version" --app-dir "$apps" > "$work/log" 2>&1; then fail "accepted a bad checksum"; fi
grep -q 'does not match its checksum' "$work/log" || { cat "$work/log" >&2; fail "unexpected download failure"; }
[[ "$(stat -f %i "$app")" == "$previous" ]] || fail "a rejected update changed the app"
cp "$archive.sha256" "$feed/$file.sha256"

# A conflicting command must leave the old installation and the command intact.
mv "$launcher" "$work/launcher"
echo "existing command" > "$launcher"
if "$installer" --app-dir "$apps" --archive "$archive" > "$work/log" 2>&1; then fail "replaced a foreign command"; fi
[[ "$(stat -f %i "$app")" == "$previous" && "$(cat "$launcher")" == "existing command" ]] || fail "failed to roll back the upgrade"
mv "$work/launcher" "$launcher"
"$installer" --version "$version" --app-dir "$apps"
[[ "$(stat -f %i "$app")" != "$previous" && "$("$launcher" version)" == "meridian $version" ]] || fail "failed to upgrade"
codesign --verify --strict --deep "$app"

# A scoped uninstall must never fall back to another installation.
other="$HOME/Applications/Meridian Studio.app"
mkdir -p "$HOME/Applications"
mv "$app" "$other"
if "$installer" --uninstall --keep-agents --app-dir "$apps" > "$work/log" 2>&1; then fail "removed a copy outside --app-dir"; fi
[[ -d "$other" && -L "$launcher" ]] || fail "removed the other copy or its launcher"
mv "$other" "$app"
"$installer" --uninstall --keep-agents --app-dir "$apps"
[[ ! -e "$app" && ! -L "$launcher" ]] || fail "uninstall left the app or launcher behind"
echo "Verified checksum rejection, rollback, upgrade and removal for $file."
