#!/usr/bin/env bash
# Delete this project's regenerable build output (never source, never the exported .ipa).
# Usage: scripts/clean-build-files.sh [--dry-run]
set -euo pipefail

dry=""
[ "${1:-}" = "--dry-run" ] && dry=1

# The main checkout, even when run from a worktree.
main="$(cd "$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)"

if pgrep -x xcodebuild >/dev/null || pgrep -x swift-build >/dev/null || pgrep -x swift-test >/dev/null; then
  echo "A build or test is running; not cleaning." >&2
  exit 1
fi

shopt -s nullglob
targets=(
  "${OURTUBE_DERIVED_DATA:-$HOME/DevTemp/ourtube/derived-data}"
  "$HOME/DevTemp/smarttube/derived-data"
  "$HOME"/Library/Developer/Xcode/DerivedData/{OurTube,SmartTube}*
  "$main/OurTubeIOS/.build"
  "$main/build/sidestore/DerivedData"
  "$main"/.claude/worktrees/*/OurTubeIOS/.build
  "$main"/.claude/worktrees/*/build/sidestore/DerivedData
)

for t in "${targets[@]}"; do
  [ -d "$t" ] || continue
  echo "$(du -sh "$t" | cut -f1)  $t"
  [ -n "$dry" ] || rm -rf "$t"
done
df -h "$HOME" | tail -1 | awk '{print "Free: " $4}'
