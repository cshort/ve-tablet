#!/usr/bin/env bash
#
# update-fleet.sh — Run provision-kiosk.sh against every tablet currently plugged in.
#
# This is the "maintenance day" entry point: plug in as many tablets as you have USB
# ports (or cable up/swap them one at a time), run this once, and each one gets
# re-synced to whatever is currently pinned in kiosk.conf. provision-kiosk.sh is
# idempotent — already-done steps (install, Device Owner, debloat) are detected and
# skipped — but it always reinstalls FREEKIOSK_APK and re-pushes the full kiosk
# config. So:
#   - bumping FREEKIOSK_APK in kiosk.conf to a newer *tested* build and running this
#     is how the fleet's app version gets updated (there's no over-the-air update
#     without a paid FreeKiosk Cloud licence — see docs/tablet-maintenance.md)
#   - any config drift (someone fat-fingered a setting in the FreeKiosk UI) gets
#     corrected back to what's in kiosk.conf
#
# This does NOT touch the Android OS itself — there's no reliable ADB lever for that
# across tablet models. Check each tablet's own Settings > System > System update
# periodically; see docs/tablet-maintenance.md.
#
# Usage:
#   ./update-fleet.sh [-c kiosk.conf] [-y]
#
#   -c FILE   Config file, passed straight through to provision-kiosk.sh
#   -y        Don't ask for confirmation on each tablet
#   -h        Show this help

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONFIG_ARG=()
YES_ARG=()

while getopts ":c:yh" opt; do
  case "$opt" in
    c) CONFIG_ARG=(-c "$OPTARG") ;;
    y) YES_ARG=(-y) ;;
    h) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    :) echo "Option -$OPTARG needs a value (see -h)" >&2; exit 1 ;;
    *) echo "Unknown option -$OPTARG (see -h)" >&2; exit 1 ;;
  esac
done

command -v adb >/dev/null 2>&1 || { echo "adb not found. Install it with: brew install android-platform-tools" >&2; exit 1; }

SERIALS="$(adb devices | tr -d '\r' | awk 'NR>1 && $2=="device" {print $1}')"
if [ -z "$SERIALS" ]; then
  echo "No tablets connected (adb devices shows none in \"device\" state)." >&2
  exit 1
fi

COUNT="$(printf '%s\n' "$SERIALS" | wc -l | tr -d ' ')"
echo "Found $COUNT tablet(s):"
printf '%s\n' "$SERIALS" | sed 's/^/  /'
echo

RESULTS=()
for serial in $SERIALS; do
  echo "==================== $serial ===================="
  if "$SCRIPT_DIR/provision-kiosk.sh" "${CONFIG_ARG[@]+${CONFIG_ARG[@]}}" -s "$serial" "${YES_ARG[@]+${YES_ARG[@]}}"; then
    RESULTS+=("  OK      $serial")
  else
    RESULTS+=("  FAILED  $serial  (see logs/)")
  fi
  echo
done

echo "==================== Summary ===================="
printf '%s\n' "${RESULTS[@]}"
printf '%s\n' "${RESULTS[@]}" | grep -q FAILED && exit 1
exit 0
