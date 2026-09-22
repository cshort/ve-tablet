#!/usr/bin/env bash
#
# provision-kiosk.sh — Turn an Android tablet into a locked-down FreeKiosk kiosk over ADB.
#
# What it does, in order:
#   1. Checks ADB, picks the tablet, and reads its model / Android version / Go edition flag
#   2. Pre-flight: no accounts on the device, no other Device Owner app
#   3. Removes old kiosk apps (e.g. Fully Kiosk) if listed in the config
#   4. Installs FreeKiosk (local APK, or downloads the latest release)
#   5. Sets FreeKiosk as Device Owner BEFORE it is ever opened
#   6. Grants the extra permissions FreeKiosk uses
#   7. Disables the preinstalled apps listed in the config (faster boot, more RAM)
#   8. Pushes URL, PIN and kiosk options to FreeKiosk and waits for it to apply them
#   9. Optionally reboots and checks the tablet comes back up in FreeKiosk
#
# Usage:
#   ./provision-kiosk.sh [-c kiosk.conf] [-s SERIAL] [-a path/to/FreeKiosk.apk] [-y]
#
#   -c FILE    Config file (default: kiosk.conf next to this script)
#   -s SERIAL  Device serial, required when more than one device is connected
#   -a FILE    FreeKiosk APK to install (overrides FREEKIOSK_APK in the config)
#   -y         Don't ask for confirmation before making changes
#   -h         Show this help
#
# Before running on a tablet:
#   - Factory reset it (or remove every account), skip adding a Google account in setup
#   - Enable Developer options and USB debugging, connect USB, tap "Allow" on the tablet
#
# Safe to re-run: steps that are already done are detected and skipped. On re-runs the
# PIN in the config must match the PIN already set on the tablet.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PKG="com.freekiosk"
ADMIN="com.freekiosk/.DeviceAdminReceiver"
MAIN_ACTIVITY="com.freekiosk/.MainActivity"
RELEASES_API="https://api.github.com/repos/RushB-fr/freekiosk/releases/latest"
RELEASES_PAGE="https://github.com/RushB-fr/freekiosk/releases"

CONFIG="$SCRIPT_DIR/kiosk.conf"
SERIAL=""
APK_ARG=""
ASSUME_YES=false

# ---------------------------------------------------------------- output helpers
if [ -t 1 ]; then
  BOLD=$'\033[1m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'; RESET=$'\033[0m'
else
  BOLD=""; GREEN=""; YELLOW=""; RED=""; RESET=""
fi
step() { printf '\n%s==> %s%s\n' "$BOLD" "$*" "$RESET"; }
ok()   { printf '%s  ✓ %s%s\n' "$GREEN" "$*" "$RESET"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '%s  ! %s%s\n' "$YELLOW" "$*" "$RESET"; }
die()  { printf '\n%s  ✗ %s%s\n\n' "$RED" "$*" "$RESET" >&2; exit 1; }

usage() { sed -n '2,33p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

# ---------------------------------------------------------------- arguments
while getopts ":c:s:a:yh" opt; do
  case "$opt" in
    c) CONFIG="$OPTARG" ;;
    s) SERIAL="$OPTARG" ;;
    a) APK_ARG="$OPTARG" ;;
    y) ASSUME_YES=true ;;
    h) usage ;;
    :) die "Option -$OPTARG needs a value (see -h)" ;;
    *) die "Unknown option -$OPTARG (see -h)" ;;
  esac
done

# ---------------------------------------------------------------- config defaults
KIOSK_URL=""
KIOSK_PIN=""
FREEKIOSK_APK=""
PRODUCTION_MODE=true
KEEP_SCREEN_ON=true
AUTO_LAUNCH_ON_BOOT=true
AUTO_RELAUNCH_APP=""
AUTO_RELOAD=""
ALLOW_NOTIFICATIONS=false
ALLOW_POWER_BUTTON=""
ALLOW_SYSTEM_INFO=""
STATUS_BAR_ENABLED=""
BLOCK_FACTORY_RESET=""
BRIGHTNESS_MANAGEMENT_ENABLED=""
DEFAULT_BRIGHTNESS=""
SCREENSAVER_ENABLED=""
REST_API_ENABLED=false
REST_API_PORT="8080"
REST_API_KEY=""
MQTT_ENABLED=false
MQTT_BROKER_URL=""
MQTT_PORT="1883"
MQTT_USERNAME=""
MQTT_PASSWORD=""
MQTT_DEVICE_NAME=""
EXTRA_ARGS=()
UNINSTALL_PACKAGES=()
DEBLOAT=true
DISABLE_PACKAGES=()
REBOOT_TEST=true
DISABLE_ADB_WHEN_DONE=false

[ -f "$CONFIG" ] || die "Config not found: $CONFIG
    Copy kiosk.conf.example to kiosk.conf and edit it first."
# shellcheck source=/dev/null
. "$CONFIG"
[ -n "$APK_ARG" ] && FREEKIOSK_APK="$APK_ARG"

[ -n "$KIOSK_URL" ] || die "KIOSK_URL is empty in $CONFIG"
case "$KIOSK_URL" in http://*|https://*) ;; *) die "KIOSK_URL must start with http:// or https://" ;; esac

if [ -z "$KIOSK_PIN" ]; then
  printf 'Kiosk PIN (4-6 digits): '; read -r -s KIOSK_PIN; echo
fi
case "$KIOSK_PIN" in
  ''|*[!0-9]*) die "KIOSK_PIN must be 4-6 digits" ;;
esac
[ "${#KIOSK_PIN}" -ge 4 ] && [ "${#KIOSK_PIN}" -le 6 ] || die "KIOSK_PIN must be 4-6 digits"

for v in PRODUCTION_MODE KEEP_SCREEN_ON AUTO_LAUNCH_ON_BOOT AUTO_RELAUNCH_APP AUTO_RELOAD ALLOW_NOTIFICATIONS \
         ALLOW_POWER_BUTTON ALLOW_SYSTEM_INFO STATUS_BAR_ENABLED BLOCK_FACTORY_RESET \
         BRIGHTNESS_MANAGEMENT_ENABLED SCREENSAVER_ENABLED \
         REST_API_ENABLED MQTT_ENABLED DEBLOAT REBOOT_TEST DISABLE_ADB_WHEN_DONE; do
  case "${!v}" in true|false|"") ;; *) die "$v must be true or false (got '${!v}')" ;; esac
done

if [ -n "$DEFAULT_BRIGHTNESS" ]; then
  case "$DEFAULT_BRIGHTNESS" in
    0|1|0.[0-9]|0.[0-9][0-9]|1.0) ;;
    *) die "DEFAULT_BRIGHTNESS must be between 0 and 1 (got '$DEFAULT_BRIGHTNESS')" ;;
  esac
fi

command -v adb >/dev/null 2>&1 || die "adb not found. Install it with: brew install android-platform-tools"

# ---------------------------------------------------------------- device selection
step "Finding the tablet"
DEVICES="$(adb devices | tr -d '\r' | awk 'NR>1 && NF>=2 {print $1" "$2}')"

if [ -z "$SERIAL" ]; then
  COUNT="$(printf '%s\n' "$DEVICES" | grep -c ' device$' || true)"
  if [ "$COUNT" -eq 0 ]; then
    if printf '%s\n' "$DEVICES" | grep -q ' unauthorized$'; then
      die "Tablet is connected but not authorized. Tap \"Allow\" on the USB debugging prompt, then re-run."
    fi
    die "No tablet found. Check the cable (must support data) and that USB debugging is on."
  elif [ "$COUNT" -gt 1 ]; then
    die "More than one device connected. Pick one with -s:
$(printf '%s\n' "$DEVICES" | sed 's/^/      /')"
  fi
  SERIAL="$(printf '%s\n' "$DEVICES" | awk '$2=="device"{print $1; exit}')"
else
  STATE="$(printf '%s\n' "$DEVICES" | awk -v s="$SERIAL" '$1==s{print $2}')"
  [ "$STATE" = "device" ] || die "Device $SERIAL not ready (state: ${STATE:-not connected})"
fi

A() { adb -s "$SERIAL" "$@"; }
S() { adb -s "$SERIAL" shell "$@" | tr -d '\r'; }

# Quote a value for the tablet's shell (adb shell joins arguments into one command line).
q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

refresh_packages() { PACKAGES="$(S pm list packages)"; }
installed() { printf '%s\n' "$PACKAGES" | grep -qx "package:$1"; }

# ---------------------------------------------------------------- logging
mkdir -p "$SCRIPT_DIR/logs"
LOG="$SCRIPT_DIR/logs/provision-$SERIAL-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG") 2>&1

MODEL="$(S getprop ro.product.model)"
MANUFACTURER="$(S getprop ro.product.manufacturer)"
ANDROID="$(S getprop ro.build.version.release)"
SDK="$(S getprop ro.build.version.sdk)"
LOW_RAM="$(S getprop ro.config.low_ram)"

ok "$MANUFACTURER $MODEL  (serial $SERIAL)"
info "Android $ANDROID (API $SDK)$( [ "$LOW_RAM" = "true" ] && echo ', Android Go edition' )"
info "Log file: $LOG"
[ "${SDK:-0}" -ge 26 ] || die "FreeKiosk needs Android 8.0 or later."

# ---------------------------------------------------------------- pre-flight checks
step "Pre-flight checks"
refresh_packages

OWNERS="$(S dpm list-owners)"
ALREADY_OWNER=false
if printf '%s\n' "$OWNERS" | grep -q "$PKG/"; then
  ALREADY_OWNER=true
  ok "FreeKiosk is already Device Owner (re-run: skipping that step)"
elif printf '%s\n' "$OWNERS" | grep -q "DeviceOwner"; then
  die "Another app is Device Owner:
$(printf '%s\n' "$OWNERS" | sed 's/^/      /')
    Remove it from inside that app (e.g. Fully: Device Owner Settings > Remove Device Owner),
    or factory reset the tablet, then re-run."
else
  ok "No Device Owner set yet"
fi

if [ "$ALREADY_OWNER" = false ]; then
  ACCOUNTS="$(S dumpsys account | grep -m1 -E '^[[:space:]]*Accounts:[[:space:]]*[0-9]+' | grep -oE '[0-9]+' || true)"
  if [ -z "$ACCOUNTS" ]; then
    warn "Couldn't read the account count; continuing. If Device Owner fails, remove all accounts."
  elif [ "$ACCOUNTS" -gt 0 ]; then
    die "The tablet has $ACCOUNTS account(s). Remove them all in Settings > Accounts
    (or factory reset and skip adding an account), then re-run.
    You can add your Google account back after provisioning."
  else
    ok "No accounts on the device"
  fi
fi

# ---------------------------------------------------------------- confirmation
step "Planned changes"
info "Kiosk URL:        $KIOSK_URL"
info "PIN:              (set, ${#KIOSK_PIN} digits)"
EXTRA_SETTINGS=""
for pair in "auto_relaunch:$AUTO_RELAUNCH_APP" "allow_system_info:$ALLOW_SYSTEM_INFO" \
            "status_bar_enabled:$STATUS_BAR_ENABLED" "block_factory_reset:$BLOCK_FACTORY_RESET" \
            "brightness_management:$BRIGHTNESS_MANAGEMENT_ENABLED" "default_brightness:$DEFAULT_BRIGHTNESS" \
            "screensaver_enabled:$SCREENSAVER_ENABLED"; do
  val="${pair#*:}"
  [ -n "$val" ] && EXTRA_SETTINGS="$EXTRA_SETTINGS ${pair%%:*}=$val"
done
[ -n "$EXTRA_SETTINGS" ] && info "Extra settings:  $EXTRA_SETTINGS"
[ "${#UNINSTALL_PACKAGES[@]}" -gt 0 ] && info "Uninstall:        ${UNINSTALL_PACKAGES[*]}"
info "Disable apps:     $( [ "$DEBLOAT" = true ] && echo "${#DISABLE_PACKAGES[@]} listed in config" || echo "no" )"
info "Reboot test:      $REBOOT_TEST"
info "Turn off ADB:     $DISABLE_ADB_WHEN_DONE"
if [ "$ASSUME_YES" != true ]; then
  printf '\nProceed with %s %s? [y/N] ' "$MANUFACTURER" "$MODEL"
  read -r REPLY
  case "$REPLY" in y|Y|yes|YES) ;; *) die "Cancelled, nothing changed." ;; esac
fi

# ---------------------------------------------------------------- remove old kiosk apps
if [ "${#UNINSTALL_PACKAGES[@]}" -gt 0 ]; then
  step "Removing old apps"
  for p in "${UNINSTALL_PACKAGES[@]}"; do
    if installed "$p"; then
      if A uninstall "$p" | grep -q Success; then ok "Uninstalled $p"; else warn "Couldn't uninstall $p"; fi
    else
      info "$p not installed"
    fi
  done
  refresh_packages
fi

# ---------------------------------------------------------------- get + install FreeKiosk
step "Installing FreeKiosk"
if [ -z "$FREEKIOSK_APK" ]; then
  command -v curl >/dev/null 2>&1 || die "curl not found; set FREEKIOSK_APK in the config instead."
  info "No APK set; looking up the latest release on GitHub"
  APK_URL="$(curl -fsSL "$RELEASES_API" 2>/dev/null \
    | grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]+\.apk"' \
    | head -1 | sed -E 's/.*"(https[^"]+)"$/\1/')"
  [ -n "$APK_URL" ] || die "Couldn't find an APK via the GitHub API (possibly rate-limited).
    Download it from $RELEASES_PAGE and set FREEKIOSK_APK in the config."
  mkdir -p "$SCRIPT_DIR/cache"
  FREEKIOSK_APK="$SCRIPT_DIR/cache/$(basename "$APK_URL")"
  if [ ! -f "$FREEKIOSK_APK" ]; then
    curl -fL --progress-bar -o "$FREEKIOSK_APK" "$APK_URL" || { rm -f "$FREEKIOSK_APK"; die "Download failed: $APK_URL"; }
  fi
  warn "Using $(basename "$FREEKIOSK_APK"). The latest release can be a beta; set FREEKIOSK_APK"
  warn "to a tested APK so every tablet gets the same version."
fi
[ -f "$FREEKIOSK_APK" ] || die "APK not found: $FREEKIOSK_APK"

INSTALL_OUT="$(A install -r "$FREEKIOSK_APK" 2>&1 | tr -d '\r')"
if printf '%s\n' "$INSTALL_OUT" | grep -q Success; then
  ok "Installed $(basename "$FREEKIOSK_APK")"
else
  die "Install failed:
$(printf '%s\n' "$INSTALL_OUT" | sed 's/^/      /')"
fi
refresh_packages
installed "$PKG" || die "FreeKiosk doesn't show as installed after install."

# ---------------------------------------------------------------- device owner
step "Setting Device Owner"
if [ "$ALREADY_OWNER" = true ]; then
  ok "Already Device Owner"
else
  DO_OUT="$(S dpm set-device-owner "$ADMIN" 2>&1)"
  if printf '%s\n' "$DO_OUT" | grep -q Success; then
    ok "FreeKiosk is now Device Owner"
  else
    printf '%s\n' "$DO_OUT" | sed 's/^/      /'
    if printf '%s\n' "$DO_OUT" | grep -qi "already an admin\|Not active admin"; then
      die "FreeKiosk was opened (or granted admin) before this step. Fix:
      adb -s $SERIAL uninstall $PKG
    then re-run this script. Don't open FreeKiosk before the script finishes."
    elif printf '%s\n' "$DO_OUT" | grep -qi "account"; then
      die "Android still sees an account. Remove all accounts (or factory reset) and re-run."
    else
      die "Setting Device Owner failed (see above). A factory reset usually clears this."
    fi
  fi
fi
S dpm list-owners | grep -q "$PKG/" || die "Device Owner check failed after setting it."

# ---------------------------------------------------------------- permissions
step "Granting extra permissions"
if S appops set "$PKG" android:get_usage_stats allow >/dev/null 2>&1; then ok "Usage access"; else warn "Usage access grant failed (usually fine as Device Owner)"; fi
if S pm grant "$PKG" android.permission.WRITE_SECURE_SETTINGS >/dev/null 2>&1; then ok "WRITE_SECURE_SETTINGS"; else warn "WRITE_SECURE_SETTINGS grant failed (only needed for the accessibility service)"; fi

# ---------------------------------------------------------------- debloat
if [ "$DEBLOAT" = true ] && [ "${#DISABLE_PACKAGES[@]}" -gt 0 ]; then
  step "Disabling unused preinstalled apps"
  N_OK=0; N_SKIP=0; N_FAIL=0
  for p in "${DISABLE_PACKAGES[@]}"; do
    if ! installed "$p"; then N_SKIP=$((N_SKIP+1)); continue; fi
    if S pm disable-user --user 0 "$p" 2>&1 | grep -q "disabled"; then
      N_OK=$((N_OK+1))
    else
      N_FAIL=$((N_FAIL+1)); warn "Couldn't disable $p"
    fi
  done
  ok "Disabled $N_OK app(s); $N_SKIP not present on this model; $N_FAIL failed"
  info "Undo any of them later with: adb shell pm enable PACKAGE_NAME"
fi

# ---------------------------------------------------------------- configure FreeKiosk
step "Configuring FreeKiosk"
CMD="am start -n $MAIN_ACTIVITY --es pin $(q "$KIOSK_PIN") --es url $(q "$KIOSK_URL") --ez kiosk_enabled true"
add_bool() { [ -n "$2" ] && CMD="$CMD --ez $1 $2"; }
add_str()  { [ -n "$2" ] && CMD="$CMD --es $1 $(q "$2")"; }

[ "$PRODUCTION_MODE" = true ] && add_str test_mode "false"
[ "$PRODUCTION_MODE" = false ] && add_str test_mode "true"
[ "$AUTO_LAUNCH_ON_BOOT" = true ] && add_str auto_launch "true"
add_bool keep_screen_on "$KEEP_SCREEN_ON"
add_bool auto_relaunch "$AUTO_RELAUNCH_APP"
add_bool auto_reload "$AUTO_RELOAD"
add_bool allow_notifications "$ALLOW_NOTIFICATIONS"
add_bool allow_power_button "$ALLOW_POWER_BUTTON"
add_bool allow_system_info "$ALLOW_SYSTEM_INFO"
add_bool status_bar_enabled "$STATUS_BAR_ENABLED"
add_bool block_factory_reset "$BLOCK_FACTORY_RESET"
add_bool brightness_management_enabled "$BRIGHTNESS_MANAGEMENT_ENABLED"
add_str default_brightness "$DEFAULT_BRIGHTNESS"
add_bool screensaver_enabled "$SCREENSAVER_ENABLED"

if [ "$REST_API_ENABLED" = true ]; then
  [ -n "$REST_API_KEY" ] || die "REST_API_ENABLED is true but REST_API_KEY is empty."
  add_str rest_api_enabled "true"; add_str rest_api_port "$REST_API_PORT"; add_str rest_api_key "$REST_API_KEY"
fi
if [ "$MQTT_ENABLED" = true ]; then
  [ -n "$MQTT_BROKER_URL" ] || die "MQTT_ENABLED is true but MQTT_BROKER_URL is empty."
  add_str mqtt_enabled "true"; add_str mqtt_broker_url "$MQTT_BROKER_URL"; add_str mqtt_port "$MQTT_PORT"
  add_str mqtt_username "$MQTT_USERNAME"; add_str mqtt_password "$MQTT_PASSWORD"
  add_str mqtt_device_name "${MQTT_DEVICE_NAME:-$MODEL}"
fi
for a in ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}; do CMD="$CMD $(q "$a")"; done

A logcat -c >/dev/null 2>&1
S "$CMD" >/dev/null 2>&1 || die "Couldn't start FreeKiosk with the configuration."
info "Settings sent; waiting for FreeKiosk to apply them..."

APPLIED=false
for _ in $(seq 1 45); do
  sleep 1
  LOGS="$(A logcat -d -s FreeKiosk-ADB 2>/dev/null | tr -d '\r')"
  if printf '%s\n' "$LOGS" | grep -qi "Invalid PIN\|PIN required"; then
    die "FreeKiosk rejected the PIN. This tablet already has a different PIN set;
    put that PIN in the config (or clear FreeKiosk's data) and re-run."
  fi
  if printf '%s\n' "$LOGS" | grep -q "SETTINGS_LOADED"; then APPLIED=true; break; fi
done
if [ "$APPLIED" = true ]; then
  ok "Configuration applied"
else
  warn "Didn't see FreeKiosk confirm within 45s. Check the tablet screen; it may still have applied."
fi
UNKNOWN="$(printf '%s\n' "${LOGS:-}" | grep -i "unknown" || true)"
[ -n "$UNKNOWN" ] && warn "FreeKiosk reported unrecognized settings:" && printf '%s\n' "$UNKNOWN" | sed 's/^/      /'

# ---------------------------------------------------------------- reboot test
wait_for_boot() {
  local state booted
  for _ in $(seq 1 90); do
    sleep 2
    state="$(adb -s "$SERIAL" get-state 2>/dev/null | tr -d '\r')"
    [ "$state" = "device" ] || continue
    booted="$(S getprop sys.boot_completed 2>/dev/null)"
    [ "$booted" = "1" ] && return 0
  done
  return 1
}
kiosk_in_front() {
  S dumpsys activity activities 2>/dev/null | grep -E "topResumedActivity|ResumedActivity:" | grep -q "$PKG/"
}

if [ "$REBOOT_TEST" = true ]; then
  step "Reboot test"
  A reboot
  info "Rebooting; this can take a couple of minutes on Go tablets..."
  wait_for_boot || die "Tablet didn't come back within 3 minutes. Check it manually."
  ok "Tablet booted"
  FRONT=false
  for _ in $(seq 1 30); do
    if kiosk_in_front; then FRONT=true; break; fi
    sleep 2
  done
  if [ "$FRONT" = true ]; then ok "FreeKiosk started on its own after reboot"
  else warn "FreeKiosk isn't in front 60s after boot. Check auto-launch and the Home app setting."; fi
else
  kiosk_in_front && ok "FreeKiosk is in the foreground" || warn "FreeKiosk isn't in the foreground yet."
fi

# ---------------------------------------------------------------- summary
step "Done: $MANUFACTURER $MODEL ($SERIAL)"
info "Device Owner:  $(S dpm list-owners | grep -q "$PKG/" && echo yes || echo NO)"
info "Kiosk URL:     $KIOSK_URL"
[ "$REST_API_ENABLED" = true ] && info "REST API:      http://$(S ip -4 addr show wlan0 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2}'):$REST_API_PORT"
echo
info "Manual checks on the tablet:"
info "  1. Open FreeKiosk settings (tap 5x bottom-right, enter PIN) and turn on the"
info "     Home launcher option if your version doesn't have it on already."
info "  2. Try Home, Recent apps and swiping down from the top; none should escape."
info "  3. Add a Google account afterwards only if you want Play Store updates."

if [ "$DISABLE_ADB_WHEN_DONE" = true ]; then
  warn "Turning off USB debugging now; this disconnects ADB."
  S settings put global adb_enabled 0 >/dev/null 2>&1 || true
else
  info "  4. Turn off USB debugging when you're happy (or set DISABLE_ADB_WHEN_DONE=true)."
fi
echo
