#!/usr/bin/env bash
# Exercise the real archive and installer without opening a window or connecting agents.
# With no archive, produce an ad hoc package and discard it after the check.
# stdout is the preflight report. Keep diagnostics on stderr.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
fail() { stage="$stage: $*"; echo "check-package: $*" >&2; exit 1; }
stage="arguments and temporary workspace"
finish() {
    local status=$?
    if [[ $status -ne 0 ]]; then
        echo "FAIL  $stage (exit $status)"
        echo "SKIP  remaining checks after first failure"
    fi
    rm -rf "$work"
}
trap finish EXIT
release=false
fixtures=false
prior=""
if [[ "${1:-}" == --release ]]; then release=true; shift; fi
if [[ "${1:-}" == --previous ]]; then
    [[ $# -eq 3 && -f "${2:-}" ]] || fail "--previous needs an earlier archive followed by the candidate"
    prior="$2"
    if [[ "$prior" != /* ]]; then prior="$PWD/$prior"; fi
    shift 2
fi
if [[ "${1:-}" == --fixtures && $# -eq 1 ]] && ! $release; then
    fixtures=true
elif [[ $# -eq 0 ]] && ! $release; then
    stage="temporary ad hoc build and packaging"
    unset MERIDIAN_SIGN_IDENTITY MERIDIAN_NOTARY_KEY MERIDIAN_NOTARY_PROFILE
    archive="$(MERIDIAN_DIST_DIR="$work/dist" MERIDIAN_SKIP_RECIPES=1 "$root/script/package.sh")"
elif [[ $# -eq 1 && "${1:-}" != -* ]]; then
    folder="$(cd "$(dirname "$1")" && pwd)" || fail "no such archive directory"
    archive="$folder/$(basename "$1")"
else
    fail "usage: $0 [--fixtures | [--release] [--previous OLD] Meridian-<version>-macos-arm64.tar.gz]"
fi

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
install_candidate() {
    if $release; then set -- --require-release "$@"; fi
    "$installer" --app-dir "$apps" "$@"
}
reject() {
    local reason="$1"
    shift
    if install_candidate "$@" > "$work/log" 2>&1; then fail "accepted invalid input: $reason"; fi
    grep -Fq -- "$reason" "$work/log" || { cat "$work/log" >&2; fail "expected: $reason"; }
}

# No build or executable payload. Even a regression in validation is confined
# to this temporary home, and an unrelated command must survive every failure.
if $fixtures; then
    stage="isolated installer rejection fixtures"
    file=Meridian-0.0.1-macos-arm64.tar.gz
    mkdir -p "Meridian Studio.app" "$(dirname "$launcher")" "$work/tools"
    echo "existing command" > "$launcher"
    tar -czf "$file" "Meridian Studio.app"
    reject 'missing checksum' --archive "$file"
    cp "$file" renamed.tar.gz
    shasum -a 256 renamed.tar.gz > "$file.sha256"
    reject 'does not match its checksum' --archive "$file"
    shasum -a 256 "$file" > "$file.sha256"
    reject 'expected version 0.0.2, got 0.0.1' --archive "$file" --version 0.0.2
    reject 'expected Meridian Studio' --archive "$file"
    echo 'corruption' >> "$file"
    reject 'does not match its checksum' --archive "$file"
    for tool in uname sw_vers cut plutil pgrep; do
        ln -s "$(command -v "$tool")" "$work/tools/$tool"
    done
    if PATH="$work/tools" /bin/bash "$installer" --app-dir "$apps" --archive "$file" > "$work/log" 2>&1; then
        fail "continued without shasum"
    fi
    grep -Fq 'missing required tool: shasum' "$work/log" || { cat "$work/log" >&2; fail "wrong missing tool"; }
    [[ ! -e "$apps" && "$(cat "$launcher")" == "existing command" ]] || fail "rejected package changed the installation"
    echo "PASS  missing or misnamed checksum, mismatched version, incomplete app, corrupt archive and missing shasum"
    echo "SKIP  fixture-only run, no real package exercised"
    exit 0
fi

stage="candidate name, SHA-256 and sidecar"
file="$(basename "$archive")"
[[ "$file" =~ ^Meridian-([0-9]+\.[0-9]+\.[0-9]+)-macos-arm64\.tar\.gz$ ]] || fail "unexpected archive name: $file"
version="${BASH_REMATCH[1]}"
echo "Meridian  $file  macOS $(sw_vers -productVersion)  $(uname -m)"
if [[ -n "${GITHUB_SHA:-}" ]]; then echo "Checkout  $GITHUB_SHA"; fi
[[ -f "$archive" && -f "$archive.sha256" ]] || fail "expected $file and $file.sha256"
checksum="$(cd "$(dirname "$archive")" && shasum -a 256 "$file")"
[[ "$checksum" == "$(cat "$archive.sha256")" ]] || fail "checksum or filename mismatch"
echo "PASS  SHA-256 ${checksum%% *}"
echo "SKIP  Metal ray tracing recipes and interactive UI (separate Mac checks)"

stage="fresh install, signature and CLI link"
[[ ! -e "$app" && ! -e "$launcher" && ! -L "$launcher" ]] || fail "expected a clean installation directory"
install_candidate --archive "$archive" >&2
codesign --verify --strict --deep "$app"
[[ -L "$launcher" && "$launcher" -ef "$contents/Helpers/meridian" ]] || fail "wrong CLI link"
echo "PASS  fresh install, signature and CLI link in temporary home"
codesign -dv --verbose=2 "$app" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Signature|Timestamp)='
if $release; then
    stage="Developer ID, Gatekeeper and stapled notarization ticket"
    xcrun stapler validate "$app" >&2
    echo "PASS  Developer ID Application, Gatekeeper and stapled notarization ticket"
else
    echo "SKIP  Developer ID, Gatekeeper and stapled ticket (use --release for distribution)"
fi
stage="bundle, Studio, CLI and Metal versions"
[[ "$("$launcher" version)" == "meridian $version" ]] || fail "CLI version differs from archive"
studio="$(plutil -extract CFBundleExecutable raw "$contents/Info.plist")"
[[ "$studio" == 'Meridian Studio' ]] || fail "wrong CFBundleExecutable"
[[ "$(plutil -extract CFBundlePackageType raw "$contents/Info.plist")" == APPL ]] || fail "wrong bundle type"
[[ "$(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist")" == 14.0 ]] || fail "wrong minimum macOS version"
"$contents/MacOS/$studio" --help > "$work/studio"
grep -q '^Usage: meridian-studio ' "$work/studio" || fail "wrong Studio executable"
"$contents/Helpers/meridian-metal" --help > "$work/player"
grep -q '^Usage: meridian-metal ' "$work/player" || fail "wrong Metal player"
echo "PASS  local.meridian.studio, Studio, CLI and Metal player $version (arm64, macOS 14+)"

run_example() {
    if ! "$launcher" run "$1" > "$work/scene-log"; then
        tail -1 "$work/scene-log" | cut -c1-1200 >&2
        fail "could not replay $(basename "$1")"
    fi
}
resources="$contents/Resources"
for example in smoke KeyedColliders GeometryNodes; do
    stage="portable example $example"
    cmp "$root/Examples/$example.jsonl" "$resources/Examples/$example.jsonl"
    run_example "$resources/Examples/$example.jsonl"
done
stage="relocated scene bundle and save/load"
"$launcher" bundle GeometryNodes.scene.json "$work/Portable Scene" >&2
mv GeometryNodes.scene.json "$work/original.scene.json"
mv "$work/Portable Scene" "Moved Scene"
cat > readback.jsonl <<'JSON'
{"op":"load","path":"Moved Scene/main.scene.json"}
{"op":"assert","path":"/entityCount","equals":2}
{"op":"reset","terrain":false,"seed":7}
{"op":"put","name":"beacon","mesh":"sphere","position":[0,0,-5]}
{"op":"save","path":"readback.scene.json"}
{"op":"reset","terrain":false}
{"op":"assert","path":"/entityCount","equals":0}
{"op":"load","path":"readback.scene.json"}
{"op":"assert","path":"/entities/beacon/position/2","min":-5.001,"max":-4.999}
JSON
run_example readback.jsonl
echo "PASS  smoke, KeyedColliders, GeometryNodes, relocated scene bundle and save/load"

stage="installed guides, licenses and agent resources"
"$launcher" docs Installation | cmp - "$root/Docs/Installation.md"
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
echo "PASS  Meridian and ufbx licenses, guides, Claude and Codex plugins $version, marketplaces and skills"

# Start the bundled server exactly as the plugin does, without invoking any agent.
stage="bundled plugin initialization and tool discovery"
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
echo "PASS  bundled MCP engine $version and nonempty tool list"

# For a first beta the same archive still exercises replacement. If a previous
# package is available, roll back to it and upgrade across real versions.
installed_version="$version"
if [[ -n "$prior" ]]; then
    stage="restoring a previous candidate"
    install_candidate --archive "$prior" >&2
    installed_version="$("$launcher" version)"
    installed_version="${installed_version#meridian }"
    [[ "$installed_version" != "$version" ]] || fail "--previous must be a different version"
    echo "PASS  restored $installed_version over $version (prior SHA-256 $(cut -d' ' -f1 "$prior.sha256"))"
else
    echo "SKIP  cross-version rollback and upgrade (supply --previous OLD)"
fi

# Exercise the download and upgrade path with a local release and a bad sidecar first.
stage="rejection of missing and mismatched checksums"
feed="$work/releases/download/v$version"
mkdir -p "$feed"
ln -s "$archive" "$feed/$file"
previous="$(stat -f %i "$app")"
reject 'missing checksum' --archive "$feed/$file"
echo "wrong file" > "$feed/$file.sha256"
reject 'does not match its checksum' --version "$version"
[[ "$(stat -f %i "$app")" == "$previous" ]] || fail "a rejected update changed the app"
cp "$archive.sha256" "$feed/$file.sha256"
echo "PASS  missing sidecar and bad mirror checksum left the installed copy intact"

# A conflicting command must leave the old installation and the command intact.
stage="rollback after CLI conflict"
mv "$launcher" "$work/launcher"
echo "existing command" > "$launcher"
reject 'could not install Meridian' --archive "$archive"
[[ "$(stat -f %i "$app")" == "$previous" && "$(cat "$launcher")" == "existing command" ]] || fail "failed to roll back the upgrade"
mv "$work/launcher" "$launcher"
[[ "$("$launcher" version)" == "meridian $installed_version" ]] || fail "previous CLI unusable after rollback"
echo "PASS  rollback preserved the original app and unrelated command"
stage="versioned upgrade from isolated file mirror"
install_candidate --version "$version" >&2
[[ "$(stat -f %i "$app")" != "$previous" && "$("$launcher" version)" == "meridian $version" ]] || fail "failed to upgrade"
codesign --verify --strict --deep "$app"
echo "PASS  versioned download, replacement $installed_version -> $version and signature recheck"

# A scoped uninstall must never fall back to another installation.
stage="scoped removal and project preservation"
other="$HOME/Applications/Meridian Studio.app"
mkdir -p "$HOME/Applications"
mv "$app" "$other"
if "$installer" --uninstall --keep-agents --app-dir "$apps" > "$work/log" 2>&1; then fail "removed a copy outside --app-dir"; fi
[[ -d "$other" && -L "$launcher" ]] || fail "removed the other copy or its launcher"
mv "$other" "$app"
"$installer" --uninstall --keep-agents --app-dir "$apps" >&2
[[ ! -e "$app" && ! -L "$launcher" ]] || fail "uninstall left the app or launcher behind"
[[ -s "Moved Scene/main.scene.json" && -s readback.scene.json ]] || fail "uninstall removed a project"
echo "PASS  scoped uninstall with --keep-agents removed app and link, preserved projects"
echo "PASS  preflight completed for $file"
