# LCARA VE Team Tablet Provisioning

Turns a budget Android tablet into a locked-down kiosk that shows LCARA's VE (Volunteer
Examiner) exam tool (`https://lcara.net/examtools`) and nothing else, using
[FreeKiosk](https://github.com/RushB-fr/freekiosk) over ADB from a Mac or Linux machine.

## Layout

| Path | What |
|---|---|
| `provision-kiosk.sh` | End-to-end provisioning script. Installs FreeKiosk, sets it as Device Owner, debloats the tablet, pushes kiosk settings, optionally reboot-tests it. |
| `update-fleet.sh` | Runs `provision-kiosk.sh` against every tablet currently connected over USB — the "maintenance day" way to roll out an app update or fix config drift across the fleet. There's no free unattended/remote update path; see `docs/tablet-maintenance.md`. |
| `kiosk.conf.example` | Config template — copy to `kiosk.conf` and edit. `kiosk.conf` itself is gitignored since it can hold the PIN and REST/MQTT secrets. |
| `reference/` | Exported FreeKiosk settings backups from tablets that have been tested and judged ready, kept as a record of known-good configuration. |
| `docs/tablet-maintenance.md` | Maintainer-facing guide: prepping a tablet, running the script, post-provisioning checks, re-provisioning, troubleshooting, decommissioning. |
| `docs/` | Also reserved for a VE session instruction sheet (volunteer-examiner-facing, separate from tablet maintenance) — not written yet. |
| `logs/`, `cache/` | Created by the script at runtime (per-run logs, downloaded APK cache). Gitignored. |

## Quick start

```sh
cp kiosk.conf.example kiosk.conf
# edit kiosk.conf: at minimum, point FREEKIOSK_APK at a tested APK you've downloaded

# On the tablet: factory reset (or remove every account) and skip adding a Google
# account during setup, then enable Developer Options > USB debugging and plug in.

./provision-kiosk.sh
```

The script is safe to re-run against an already-provisioned tablet — already-completed
steps are detected and skipped. On a re-run, the PIN in `kiosk.conf` must match whatever
PIN is already set on that tablet.

See [`docs/tablet-maintenance.md`](docs/tablet-maintenance.md) for the full walkthrough —
tablet prep before you start, post-provisioning manual checks, troubleshooting, and how to
decommission or re-provision a tablet later.

## Things that will bite you

- **FreeKiosk must become Device Owner before it is ever opened.** Opening the app (even
  once) first, or having any account still on the device, makes `dpm set-device-owner`
  fail in ways that usually need `adb uninstall com.freekiosk` + reinstall, or a factory
  reset, to recover from. Factory reset and skip the Google account before you start.
- **Fully Kiosk Browser does not work** on Android Go 10+ — its Kiosk Mode is disabled on
  that combination, and its Home-replacement components can't be re-enabled once it's
  Device Owner. This is why the project uses FreeKiosk instead.
- Only one Device Owner can exist per device. Remove the old one (inside that app, or by
  factory reset) before provisioning with FreeKiosk.
- `kiosk.conf` is deliberately gitignored — it can carry the kiosk PIN and, if REST/MQTT
  integration is turned on, those secrets in plaintext. Don't commit it.
- FreeKiosk's GitHub "latest" release has shipped as a beta before. Prefer setting
  `FREEKIOSK_APK` to a tested local copy over letting the script auto-download.

## FreeKiosk ADB configuration reference

The full list of settings `provision-kiosk.sh` can push (`--es`/`--ez` keys passed to
`am start -n com.freekiosk/.MainActivity`) is documented in FreeKiosk's own
[`docs/adb-configuration.md`](https://github.com/RushB-fr/freekiosk/blob/main/docs/adb-configuration.md).
Not every setting in a `reference/*.json` backup has a documented ADB equivalent — some
are UI-only. `kiosk.conf.example`'s comments note which ones were deliberately left out
and why.
