# Tablet Maintenance & Prep

This is the maintainer-facing doc: how to get a tablet ready for `provision-kiosk.sh`,
what to check afterward, and how to deal with it later (re-provisioning, troubleshooting,
decommissioning). This is **not** the VE-facing session instruction sheet — that's a
separate doc, still unwritten, for volunteer examiners running a session with the
already-provisioned kit.

## 1. Before you start

- A tablet, a USB cable that supports data (not charge-only), and a Mac or Linux machine
  with `adb` installed (`brew install android-platform-tools`).
- A tested FreeKiosk APK on hand if possible (see [Pinning the APK](#pinning-the-apk)
  below). The script can download the latest GitHub release instead, but that has shipped
  as a beta before.
- Know which hardware you're provisioning. The project's reference tablet is a budget
  Allwinner/YHK-chipset model (`K6m`) on **Android Go edition**. Other tablets purchased
  for the fleet may be a different model — check `ro.config.low_ram` (`adb shell getprop
  ro.config.low_ram`) and don't assume every Go-edition quirk below transfers automatically
  until you've confirmed it on that specific model.

## 2. Factory-prep the tablet

Do this on the tablet itself, before touching ADB:

1. Factory reset it (Settings > System > Reset, or wipe it in the initial setup wizard if
   it's brand new).
2. Go through setup and **skip adding a Google account**. FreeKiosk can only become
   Device Owner when there are zero accounts on the device — add an account back later if
   you want Play Store updates.
3. Enable Developer Options (Settings > About tablet > tap Build number 7 times), then
   turn on USB debugging inside Developer Options.
4. Plug the tablet into your machine with a data-capable USB cable. Accept the "Allow USB
   debugging" prompt that appears on the tablet screen.
5. Confirm it shows up: `adb devices` should list it as `device` (not `unauthorized` or
   blank — if it's blank, check the cable and that debugging is actually on).

**Don't open FreeKiosk, and don't let any other app become Device Owner, before running
the script.** Opening FreeKiosk first (even once) converts it into an ordinary device
admin instead of Device Owner, and `dpm set-device-owner` then fails with "already an
admin / Not active admin." If that happens: `adb uninstall com.freekiosk`, reinstall, and
run the script again without opening the app in between.

If the tablet previously had **Fully Kiosk Browser** or another kiosk app installed and
set as Device Owner, remove that Device Owner first — from inside that app's own settings
(e.g. Fully: Device Owner Settings > Remove Device Owner), or by factory reset. Only one
Device Owner can exist per device, and a non-test app's Device Owner status generally
can't be stripped from the shell.

## 3. Run the script

```sh
cp kiosk.conf.example kiosk.conf   # first time only
./provision-kiosk.sh
```

It walks through: pre-flight checks (no accounts, no conflicting Device Owner) → removes
old kiosk apps listed in `UNINSTALL_PACKAGES` → installs FreeKiosk → sets it as Device
Owner → grants the extra permissions it needs → disables the bloatware listed in
`DISABLE_PACKAGES` → pushes the kiosk config → optionally reboots and verifies FreeKiosk
comes back on its own.

It asks for confirmation before changing anything (pass `-y` to skip that), and logs every
run to `logs/provision-<serial>-<timestamp>.log`.

If you have more than one tablet connected, pick one with `-s SERIAL` (see `adb devices`
for the serial).

## 4. After it finishes: manual checks

The script can't do these over ADB — do them by hand on the tablet:

1. Open FreeKiosk's own settings (tap the bottom-right corner 5 times, enter the PIN) and
   turn on the **Home launcher** option if it isn't already on — there's no ADB key for
   this toggle.
2. Press Home, open Recent apps, and swipe down from the top for the notification shade.
   None of these should be able to leave the kiosk.
3. If `REBOOT_TEST=true` (the default), the script already rebooted it once and confirmed
   FreeKiosk came back to the front on its own. If you skip that, do it manually at least
   once before handing the tablet off.
4. Decide on USB debugging: leave it on if you expect to need ADB again soon, or set
   `DISABLE_ADB_WHEN_DONE=true` in `kiosk.conf` (or run `adb shell settings put global
   adb_enabled 0` by hand) once you're happy. Turning it off disconnects ADB immediately.
5. Only add a Google account back afterward if you specifically want Play Store updates
   for FreeKiosk or WebView — it's optional and not needed for the kiosk itself to work.

## 5. Exporting a "known good" settings backup

Once a tablet's configuration has been tested and judged ready, export it as a reference:

1. On the tablet: FreeKiosk settings > Backup & Restore > Export. On Android 10+ this
   opens a save dialog — save it to Downloads.
2. Pull it: `adb pull /sdcard/Download/freekiosk-backup-<timestamp>.json reference/`

Treat these files as **secrets if REST API or MQTT are enabled** — the export includes
the REST API key and MQTT password in plaintext (it does not include the kiosk PIN,
only whether one is set). Don't commit a backup that has those fields populated;
`reference/freekiosk-backup-2026-09-21T21-41-24.json` in this repo has neither, which is
why it was safe to check in.

Restoring one onto another tablet is a manual, file-browse step in the FreeKiosk UI
(Backup & Restore > Browse device for backup file) — there's no ADB-only way to import a
full backup. `provision-kiosk.sh` instead reconstructs the equivalent state by pushing
individual `--es`/`--ez` settings from `kiosk.conf`.

## 6. Updating settings on an already-provisioned tablet

Just edit `kiosk.conf` and re-run `./provision-kiosk.sh`. Already-done steps (install,
Device Owner, debloat) are detected and skipped automatically — only the config-push step
actually changes anything. The **PIN in `kiosk.conf` must match the PIN already set on
that tablet**, or FreeKiosk will reject the change ("Invalid PIN" / "PIN required" in the
log).

## 7. Undoing things

- **Re-enable a disabled app:** `adb shell pm enable PACKAGE_NAME`
- **Remove Device Owner / fully reset FreeKiosk's config:** inside FreeKiosk's own
  settings, "Remove Device Owner" (not "Exit Kiosk Mode," which only closes the app and
  leaves Device Owner and config intact). A full factory reset also clears it.
- **If a tablet is stuck in a bad state** (e.g. Device Owner set by the wrong app, or
  FreeKiosk half-configured): factory reset is the reliable fallback. Re-run this doc from
  [step 2](#2-factory-prep-the-tablet).

## 8. Keeping the fleet updated

There is **no free, unattended, over-the-air update path** for either the FreeKiosk app
or the kiosk settings on these tablets. FreeKiosk's REST API only exposes individual
runtime controls (brightness, URL, reboot, screen on/off, etc.) — not a bulk config push —
and real remote fleet management (OTA app updates, remote config sync, a dashboard) only
exists behind **FreeKiosk Cloud**, their paid service (first device free, then a
per-device monthly licence). We decided to stay on the free, USB/ADB-based path instead
(see [[freekiosk-handoff]] in project memory for the full tradeoff if this ever needs
revisiting as the fleet grows).

What that means in practice: "updating" is a maintenance-day task you do by hand,
periodically, with every tablet physically on hand.

### Updating the FreeKiosk app

1. Check [GitHub Releases](https://github.com/RushB-fr/freekiosk/releases) for a new
   **stable** tag (not `-beta.N`).
2. Download it and test it on one spare/non-session tablet first — run
   `./provision-kiosk.sh -a path/to/new.apk -s THAT_SERIAL` and go through the
   [manual checks](#4-after-it-finishes-manual-checks) again.
3. Once it's good, update `FREEKIOSK_APK` in `kiosk.conf` to point at it.
4. Roll it out to the rest of the fleet with `./update-fleet.sh` (see below).

### Updating the whole fleet at once

`update-fleet.sh` runs `provision-kiosk.sh` against every tablet currently in `adb
devices`' `device` state, one after another:

```sh
./update-fleet.sh        # prompts per tablet, same as provision-kiosk.sh
./update-fleet.sh -y     # no prompts, for a known-good kiosk.conf
```

Because `provision-kiosk.sh` is idempotent, this is safe to run on tablets that are
already fully provisioned — Device Owner and debloat steps are skipped automatically, and
only the FreeKiosk reinstall (which is how an app version bump actually reaches a tablet)
and the config push happen. This is also the fix for **config drift** — if someone
changed a setting by hand in the FreeKiosk UI, re-running this puts it back to whatever
`kiosk.conf` says.

### Android OS security patches

This is separate from FreeKiosk and `provision-kiosk.sh` entirely — there's no reliable,
cross-OEM ADB command to script it, and the manufacturer's OTA updater package is
deliberately left enabled (never add it to `DISABLE_PACKAGES`) so the tablet *can* check
on its own. Periodically, on each tablet: Settings > System > System update > check for
updates. There's a real tradeoff here — an OS update could change behavior on a locked
Device Owner kiosk — so treat it as a deliberate, tested action per tablet rather than
something to turn on and forget, the same way we treat the FreeKiosk APK version above.

### Pinning the APK

Set `FREEKIOSK_APK` in `kiosk.conf` to a local path for a release you've already tested,
so every tablet in the fleet gets the identical build:

```sh
FREEKIOSK_APK="$HOME/Downloads/FreeKiosk-v1.2.x.apk"
```

Leave it blank and the script downloads whatever GitHub currently calls "latest" — convenient
for a one-off test tablet, risky for a batch of session tablets if that happens to be a beta.

## Troubleshooting quick reference

| Symptom | Likely cause | Fix |
|---|---|---|
| `dpm set-device-owner` fails: "already an admin / Not active admin" | FreeKiosk was opened before Device Owner was set | `adb uninstall com.freekiosk`, reinstall, re-run without opening the app |
| `dpm set-device-owner` fails, mentions an account | An account is still on the device | Remove it in Settings > Accounts, or factory reset |
| "Another app is Device Owner" | An old kiosk app (e.g. Fully) still holds it | Remove Device Owner from inside that app, or factory reset |
| FreeKiosk rejects the PIN on a re-run | `KIOSK_PIN` in `kiosk.conf` doesn't match what's already on the tablet | Put the tablet's actual current PIN in the config, or clear FreeKiosk's data (`adb shell pm clear com.freekiosk`) and start over |
| Tablet doesn't come back to FreeKiosk after reboot | Home launcher option not enabled, or boot was still in progress | Check the manual step in [section 4](#4-after-it-finishes-manual-checks); Go-edition tablets can take a couple of minutes to boot |
| `adb devices` shows nothing or `unauthorized` | Cable is charge-only, or the on-device prompt wasn't accepted | Swap the cable; re-check the USB debugging prompt on the tablet |
