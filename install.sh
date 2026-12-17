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
uninstall=false
agents=""
app_dir="${MERIDIAN_APP_DIR:-}"
name="Meridian Studio.app"

usage() {
    cat <<'TEXT'
Install Meridian Studio, the meridian command and, if you ask, the agent plugin.

  --agents LIST    Connect agents: all, or a comma-separated list of claude, codex, opencode
  --version X.Y.Z  Install a release other than the latest
  --archive FILE   Install from a package you already have
  --build          Build from this checkout instead of downloading
  --app-dir DIR    Where to put the app (default /Applications, or ~/Applications if that is not writable)
  --uninstall      Disconnect agents and remove the app and the command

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
        --app-dir) value "$@"; app_dir="$2"; shift ;;
        --build) build=true ;;
        --uninstall) uninstall=true ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; fail "unknown option $1" ;;
    esac
    shift
done
list=()
if [[ -n "$agents" ]]; then
    IFS=, read -r -a list <<< "$agents"
    for agent in "${list[@]}"; do
        case "$agent" in all|claude|codex|opencode) ;; *) fail "unknown agent $agent. Use all, claude, codex or opencode." ;; esac
    done
fi

[[ "$(uname -s)" == Darwin ]] || fail "this installer is for macOS. On Linux or Windows, build the command with: swift build -c release --product meridian"
[[ "$(uname -m)" == arm64 ]] || fail "Meridian is packaged for Apple silicon only."
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || fail "Meridian needs macOS 14 or newer."

launcher="$HOME/.local/bin/meridian"
installed=""
for folder in ${app_dir:+"$app_dir"} /Applications "$HOME/Applications"; do
    if [[ -x "$folder/$name/Contents/Helpers/meridian" ]]; then installed="$folder/$name"; break; fi
done
studio_running() { pgrep -f "^$1/Contents/MacOS/Meridian Studio" > /dev/null; }

if $uninstall; then
    [[ -n "$installed" ]] || fail "Meridian is not installed."
    if studio_running "$installed"; then fail "quit Meridian Studio first."; fi
    "$installed/Contents/Helpers/meridian" agents remove all || echo "Some agents could not be disconnected. See above." >&2
    # Leave the command alone if it points at another copy, such as a checkout.
    if [[ -L "$launcher" && "$launcher" -ef "$installed/Contents/Helpers/meridian" ]]; then rm "$launcher"; echo "Removed $launcher"; fi
    rm -rf "$installed"
    echo "Removed $installed"
    exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if $build; then
    [[ -z "$archive" ]] || fail "use --build or --archive, not both."
    here="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" && pwd)"
    [[ -x "$here/script/package.sh" ]] || fail "--build must run from a Meridian checkout."
    command -v swift > /dev/null || fail "--build needs Swift 6.2 or newer. Install Xcode first."
    archive="$("$here/script/package.sh")"
elif [[ -z "$archive" ]]; then
    base="${MERIDIAN_DOWNLOAD_BASE:-https://github.com/$repository/releases}"
    if [[ "$version" == latest ]]; then
        # The latest release redirects to its tag.
        tag="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$base/latest" 2>/dev/null | sed 's#.*/##')" || tag=""
        [[ "$tag" == v[0-9]* ]] || fail "no release was found at $base. From a checkout, run ./install.sh --build"
        version="${tag#v}"
    fi
    version="${version#v}"
    file="Meridian-$version-macos-arm64.tar.gz"
    echo "Downloading Meridian $version"
    curl -fL --progress-bar -o "$work/$file" "$base/download/v$version/$file" || fail "could not download $file"
    curl -fsSL -o "$work/$file.sha256" "$base/download/v$version/$file.sha256" || fail "could not download the checksum"
    (cd "$work" && shasum -a 256 -c "$file.sha256" > /dev/null) || fail "the download does not match its checksum."
    archive="$work/$file"
fi
[[ -f "$archive" ]] || fail "no package at $archive"
mkdir "$work/unpacked"
tar -C "$work/unpacked" -xzf "$archive"
new="$work/unpacked/$name"
[[ -x "$new/Contents/Helpers/meridian" ]] || fail "the package is incomplete."
codesign --verify --strict --deep "$new" || fail "the package's signature is not valid."

if [[ -z "$app_dir" ]]; then
    if [[ -n "$installed" ]]; then app_dir="$(dirname "$installed")"
    elif [[ -w /Applications ]]; then app_dir=/Applications
    else app_dir="$HOME/Applications"; fi
fi
mkdir -p "$app_dir"
app="$(cd "$app_dir" && pwd)/$name"
if [[ -e "$app" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null)" == local.meridian.studio ]] || fail "another app is already at $app"
    if studio_running "$app"; then fail "quit Meridian Studio first. It may hold unsaved work."; fi
    mv "$app" "$work/previous.app"
fi
if ! mv "$new" "$app"; then
    if [[ -d "$work/previous.app" ]]; then mv "$work/previous.app" "$app"; fi
    fail "could not write to $app_dir"
fi
meridian="$app/Contents/Helpers/meridian"
echo "Installed $("$meridian" version) in $app"
"$meridian" agents link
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
