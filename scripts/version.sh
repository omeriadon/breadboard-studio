#!/bin/bash
# Usage: version.sh marketing   -> MARKETING_VERSION from Version.xcconfig
#        version.sh build       -> number of commits in this checkout
# The build number needs the whole history, so a missing or shallow one is an error.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

fail() { echo "error: $1" >&2; exit 1; }

case "${1:-}" in
marketing)
    version="$(sed -n 's/^MARKETING_VERSION *= *\([0-9.]*\) *$/\1/p' "$ROOT/Version.xcconfig")"
    [[ -n "$version" ]] || fail "no MARKETING_VERSION in $ROOT/Version.xcconfig"
    echo "$version"
    ;;
build)
    # .git must be this checkout's own, not that of a repository the source was unpacked into.
    [[ -e "$ROOT/.git" ]] || fail "no git history in $ROOT, so there is no build number. Build from a git clone."
    shallow="$(git -C "$ROOT" rev-parse --is-shallow-repository)" || fail "git cannot read $ROOT"
    [[ "$shallow" == false ]] || fail "shallow clone, so the commit count would be wrong. Run: git fetch --unshallow"
    git -C "$ROOT" rev-list --count HEAD
    ;;
*)
    fail "usage: version.sh marketing|build"
    ;;
esac
