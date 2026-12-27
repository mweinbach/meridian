#!/usr/bin/env bash
# Install Meridian on an Apple silicon Mac.
#
#   curl -fsSL https://raw.githubusercontent.com/mweinbach/meridian/main/install.sh | bash
#   curl -fsSL .../install.sh | bash -s -- --agents all
#   ./install.sh --build --agents claude        from a checkout
#   ./install.sh --uninstall
set -euo pipefail

repository="${MERIDIAN_REPOSITORY:-mweinbach/meridian}"
version="${MERIDIAN_VERSION:-latest}"
archive=""
build=false
require_release=false
uninstall=false
keep_agents=false
agents=""
app_dir="${MERIDIAN_APP_DIR:-}"
name="Meridian Studio.app"

usage() {
    cat <<'TEXT'
Install Meridian Studio, the meridian command and, if you ask, the agent plugin.

  --agents LIST    Connect agents: all, or a comma-separated list of claude, codex, opencode
  --version X.Y.Z  Install a release other than the latest
  --archive FILE   Install from a package with a matching FILE.sha256
  --require-release  Require Developer ID and Gatekeeper approval (automatic for downloads)
  --build          Build from this checkout instead of downloading
  --app-dir DIR    Where to put the app (default /Applications, or ~/Applications if that is not writable)
  --uninstall      Disconnect agents and remove the app and the command
  --keep-agents    Leave agent configuration alone during removal

Projects you made with Meridian are never touched.
TEXT
}
fail() { echo "install: $*" >&2; exit 1; }
value() { [[ $# -ge 2 && -n "$2" ]] || fail "$1 needs a value."; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agents) value "$@"; agents="$2"; shift ;;
        --version) value "$@"; version="$2"; shift ;;
        --archive) value "$@"; archive="$2"; shift ;;
        --require-release) require_release=true ;;
        --app-dir) value "$@"; app_dir="$2"; shift ;;
        --build) build=true ;;
        --uninstall) uninstall=true ;;
        --keep-agents) keep_agents=true ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; fail "unknown option $1" ;;
    esac
    shift
done
if $keep_agents && ! $uninstall; then fail "--keep-agents requires --uninstall."; fi
list=()
if [[ -n "$agents" ]]; then
    IFS=, read -r -a list <<< "$agents"
    for agent in "${list[@]}"; do
        case "$agent" in all|claude|codex|opencode) ;; *) fail "unknown agent $agent. Use all, claude, codex or opencode." ;; esac
    done
fi

require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null || fail "missing required tool: $tool"
    done
}
[[ "$(uname -s)" == Darwin ]] || fail "this installer is for macOS. On Linux or Windows, build the command with: swift build -c release --product meridian"
[[ "$(uname -m)" == arm64 ]] || fail "Meridian is packaged for Apple silicon only."
require_tools sw_vers cut plutil pgrep
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || fail "Meridian needs macOS 14 or newer."

launcher="$HOME/.local/bin/meridian"
is_studio() {
    [[ ! -L "$1" && -x "$1/Contents/Helpers/meridian" &&
       "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" == local.meridian.studio ]]
}
# An explicit directory also limits the search during removal.
if [[ -z "$app_dir" ]]; then
    for folder in /Applications "$HOME/Applications"; do
        if is_studio "$folder/$name"; then app_dir="$folder"; break; fi
    done
fi
studio_running() { pgrep -f "^$1/Contents/MacOS/Meridian Studio" > /dev/null; }

if $uninstall; then
    [[ -n "$app_dir" && -d "$app_dir" ]] || fail "Meridian is not installed."
    installed="$(cd "$app_dir" && pwd)/$name"
    is_studio "$installed" || fail "no Meridian installation at $installed"
    if studio_running "$installed"; then fail "quit Meridian Studio first."; fi
    # The launcher and agent connections are shared by all copies.
    if [[ -L "$launcher" && "$launcher" -ef "$installed/Contents/Helpers/meridian" ]]; then
        if ! $keep_agents; then
            "$installed/Contents/Helpers/meridian" agents remove all || echo "Some agents could not be disconnected. See above." >&2
        fi
        rm "$launcher"
        echo "Removed $launcher"
    fi
    rm -rf "$installed"
    echo "Removed $installed"
    exit 0
fi

require_tools shasum codesign tar arch
if ! $build && [[ -z "$archive" ]]; then
    require_tools curl
    base="${MERIDIAN_DOWNLOAD_BASE:-https://github.com/$repository/releases}"
    # A file mirror also exercises the download path with a local ad hoc build.
    if [[ "$base" != file://* ]]; then require_release=true; fi
fi
if $require_release; then require_tools spctl; fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if $build; then
    [[ -z "$archive" ]] || fail "use --build or --archive, not both."
    here="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" && pwd)"
    [[ -x "$here/script/package.sh" ]] || fail "--build must run from a Meridian checkout."
    command -v swift > /dev/null || fail "--build needs Swift 6.2 or newer. Install Xcode first."
    archive="$("$here/script/package.sh")"
elif [[ -z "$archive" ]]; then
    if [[ "$version" == latest ]]; then
        # The latest release redirects to its tag.
        tag="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$base/latest" 2>/dev/null | sed 's#.*/##')" || tag=""
        [[ "$tag" == v[0-9]* ]] || fail "no release was found at $base. From a checkout, run ./install.sh --build"
        version="${tag#v}"
    fi
    version="${version#v}"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "expected a version like 2.1.0"
    file="Meridian-$version-macos-arm64.tar.gz"
    echo "Downloading Meridian $version"
    curl -fL --progress-bar -o "$work/$file" "$base/download/v$version/$file" || fail "could not download $file"
    curl -fsSL -o "$work/$file.sha256" "$base/download/v$version/$file.sha256" || fail "could not download the checksum"
    archive="$work/$file"
fi
[[ -f "$archive" ]] || fail "no package at $archive"
if [[ "$archive" != /* ]]; then archive="$PWD/$archive"; fi
[[ -f "$archive.sha256" ]] || fail "missing checksum at $archive.sha256"
# Check the selected archive, even if the checksum file names another file.
checksum="$(cd "$(dirname "$archive")" && shasum -a 256 -- "$(basename "$archive")")"
[[ "$checksum" == "$(cat "$archive.sha256")" ]] || fail "the package does not match its checksum."
filename="$(basename "$archive")"
[[ "$filename" =~ ^Meridian-([0-9]+\.[0-9]+\.[0-9]+)-macos-arm64\.tar\.gz$ ]] || fail "unexpected archive name: $filename"
expected="${BASH_REMATCH[1]}"
[[ "$version" == latest || "${version#v}" == "$expected" ]] || fail "expected version $version, got $expected."
mkdir "$work/unpacked"
tar -C "$work/unpacked" -xzf "$archive"
new="$work/unpacked/$name"
info="$new/Contents/Info.plist"
is_studio "$new" && [[ "$(plutil -extract CFBundleExecutable raw "$info")" == "Meridian Studio" ]] || fail "expected Meridian Studio."
for executable in "MacOS/Meridian Studio" Helpers/meridian Helpers/meridian-metal; do
    [[ -x "$new/Contents/$executable" ]] || fail "the package is missing $executable."
done
if $require_release; then
    # Check the distribution signature before running *any* packaged executable.
    codesign --verify --strict --deep -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13]' "$new" ||
        fail "expected a valid Developer ID Application signature."
    spctl --assess --type execute -vv "$new" || fail "Gatekeeper rejected the package."
else
    codesign --verify --strict --deep "$new" || fail "the package's signature is not valid."
fi
packaged="$(plutil -extract CFBundleShortVersionString raw "$info")"
[[ "$packaged" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$(plutil -extract CFBundleVersion raw "$info")" == "$packaged" ]] || fail "invalid app version."
[[ "$expected" == "$packaged" ]] || fail "the archive name does not match app version $packaged."
resources="$new/Contents/Resources"
for manifest in "$resources"/Agents/plugins/meridian/.{claude,codex}-plugin/plugin.json; do
    [[ "$(plutil -extract name raw "$manifest")" == meridian && "$(plutil -extract version raw "$manifest")" == "$packaged" ]] ||
        fail "expected the meridian $packaged plugin in $manifest."
done
for resource in LICENSE ufbx-LICENSE Docs/Installation.md Agents/plugins/meridian/skills/meridian/SKILL.md \
    Examples/{smoke,KeyedColliders,GeometryNodes}.jsonl; do
    [[ -s "$resources/$resource" ]] || fail "the package is missing $resource."
done
check_version() {
    local actual
    actual="$(arch -arm64 "$new/Contents/$1" --version)" || fail "could not read the arm64 $2 version."
    [[ "$actual" == "$2 $packaged" ]] || fail "expected $2 $packaged, got $actual."
}
check_version Helpers/meridian meridian
check_version Helpers/meridian-metal meridian-metal
check_version "MacOS/Meridian Studio" meridian-studio

if [[ -z "$app_dir" ]]; then
    if [[ -w /Applications ]]; then app_dir=/Applications
    else app_dir="$HOME/Applications"; fi
fi
mkdir -p "$app_dir"
app_dir="$(cd "$app_dir" && pwd)"
app="$app_dir/$name"
backup=""
if [[ -e "$app" || -L "$app" ]]; then
    is_studio "$app" || fail "another app is already at $app"
    if studio_running "$app"; then fail "quit Meridian Studio first. It may hold unsaved work."; fi
    # Keep the old app out of the EXIT trap's scratch folder until the link works.
    backup="$(mktemp -d "$app_dir/.meridian.XXXXXXXX")"
    mv "$app" "$backup/$name"
fi
meridian="$app/Contents/Helpers/meridian"
if ! mv "$new" "$app" || ! "$meridian" agents link; then
    if [[ ! -e "$new" && -d "$app" ]]; then mv "$app" "$work/rejected.app"; fi
    if [[ -n "$backup" ]]; then
        [[ ! -e "$app" ]] || fail "could not restore Meridian. The previous copy is in $backup"
        mv "$backup/$name" "$app" || fail "the previous copy is in $backup"
        rmdir "$backup"
    fi
    fail "could not install Meridian in $app_dir"
fi
if [[ -n "$backup" ]]; then rm -rf "$backup"; fi
echo "Installed meridian $packaged in $app"
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo "Add ~/.local/bin to your PATH to use the meridian command in a shell." ;;
esac

if [[ ${#list[@]} -gt 0 ]]; then
    "$meridian" agents install "${list[@]}"
else
    echo
    echo "Connect your agents with one command:"
    echo "  ~/.local/bin/meridian agents install"
    echo "or open Meridian Studio and choose Meridian Studio > Connect Agents."
fi
