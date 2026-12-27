#!/usr/bin/env bash
# Keep stdout exclusively for JSON-RPC. The workspace link selects the scene.
set -euo pipefail
cd "$(dirname "$0")/.."
# A reconnect after an engine edit must understand newly authored assets.
# Keep the existing fast path for up-to-date builds.
build_if_stale() {
    local product="$1"
    shift
    local binary=".build/release/$product"
    if [[ ! -x "$binary" || Package.swift -nt "$binary" ]] ||
        [[ -n "$(find Sources/Meridian Sources/COcean "$@" -type f \
            \( -name '*.swift' -o -name '*.[ch]' \) -newer "$binary" -print)" ]]; then
        # Linked worktrees have a .git file. Agent reconnects can otherwise
        # start a separate release build in every checkout at once.
        if [[ -f .git ]]; then
            echo "Meridian MCP needs a current $product. Build meridian and meridian-metal explicitly in this worktree before reconnecting." >&2
            exit 1
        fi
        swift build -c release -j 4 --product "$product" >&2
    fi
}
build_if_stale meridian Sources/MeridianCLI Sources/MeridianAgent
build_if_stale meridian-metal Sources/MeridianMetal
exec .build/release/meridian mcp --workspace "$PWD" "$@"
