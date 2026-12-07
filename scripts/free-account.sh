#!/usr/bin/env bash
# Switch paid-account-only entitlements OFF (or back ON) without removing them from the repo.
#
#   scripts/free-account.sh on       strip iCloud key-value sync from the app entitlements
#   scripts/free-account.sh off      restore the committed (full) entitlements
#   scripts/free-account.sh status   show which paid entitlements are currently present
#
# The committed files always keep the full set. "on" edits the working copies only; "off" brings
# them back. It also flips OurTubeICloudEntitled in the app Info.plists, which is how the app knows
# not to touch iCloud. Only that value line is edited there, so other plist edits survive "off".
# See docs/how-to/free-account-build.md.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
files=(
  "OurTubeApp/OurTubeApp/OurTubeApp.entitlements"
  "OurTubeApp/OurTubeApp/OurTubeApp-macOS.entitlements"
)
# Keys that need a paid Apple Developer Program membership.
paid_keys=("com.apple.developer.ubiquity-kvstore-identifier")

plists=(
  "OurTubeApp/OurTubeApp/Info.plist"
  "OurTubeApp/OurTubeApp/Info-macOS.plist"
)
# Info.plist boolean read by ICloudAvailability: the build's word that it has the entitlement.
flag="OurTubeICloudEntitled"

# set_flag <plist> <true|false>
set_flag() {
  sed -i '' -E "/<key>$flag<\/key>/{n;s/<(true|false)\/>/<$2\/>/;}" "$root/$1"
  [ "$(flag_value "$1")" = "$2" ] || { echo "could not set $flag in $1" >&2; exit 1; }
}
flag_value() { /usr/libexec/PlistBuddy -c "Print :$flag" "$root/$1" 2>/dev/null || echo missing; }

has_key() { /usr/libexec/PlistBuddy -c "Print :$2" "$root/$1" >/dev/null 2>&1; }

case "${1:-status}" in
  on)
    for f in "${files[@]}"; do
      for k in "${paid_keys[@]}"; do
        if has_key "$f" "$k"; then /usr/libexec/PlistBuddy -c "Delete :$k" "$root/$f"; fi
      done
    done
    for p in "${plists[@]}"; do set_flag "$p" false; done
    echo "Paid entitlements switched OFF in the working tree (committed files unchanged)."
    ;;
  off)
    for p in "${plists[@]}"; do set_flag "$p" true; done
    cd "$root" && git checkout -- "${files[@]}"
    echo "Full entitlements restored."
    ;;
  status)
    for f in "${files[@]}"; do
      for k in "${paid_keys[@]}"; do
        if has_key "$f" "$k"; then echo "ON   $k  ($f)"; else echo "OFF  $k  ($f)"; fi
      done
    done
    for p in "${plists[@]}"; do
      case "$(flag_value "$p")" in
        true) echo "ON   $flag  ($p)" ;;
        false) echo "OFF  $flag  ($p)" ;;
        *) echo "MISSING  $flag  ($p)" ;;
      esac
    done
    ;;
  *) echo "usage: $0 on|off|status" >&2; exit 2 ;;
esac
