# HyperOS Battery Policy Unlock

Fixes the blank "Battery saver / 省电策略" page in **HyperOS 4 (Android 17)** app info screens,
where the whole policy section is missing and cannot be changed.

For Xiaomi / Redmi / POCO devices running HyperOS 4. Requires KernelSU, Magisk or APatch.

> No system partition is modified and no APK is patched. Only PowerKeeper's data layer is maintained,
> so everything is reversible.

---

## Symptom

In **Settings → Apps → App info → Battery saver**, some apps show only the battery usage card
and the bottom action bar — the entire policy list (Unlimited / Intelligent / Restrict background)
is gone, so the policy cannot be changed.

Confirmed affected: `com.miui.home`, `com.android.settings`, `com.miui.securitycenter`,
`com.android.systemui`, `com.miui.notification`, `com.miui.aod`, `com.xiaomi.misettings`,
`com.google.android.gms`.

A related symptom: setting an app to "Unlimited" silently falls back to "Intelligent".

## Root cause

The page is `com.miui.powercenter.legacypowerrank.PowerDetailActivity` in `com.miui.securitycenter`.
The policy block (`single_choice_preference_group` plus its description) is hidden by default and is
only revealed when `PowerDetailFragment$b.doInBackground()` returns a non-null string.

That `AsyncTask` has to pass three gates; any failure returns `null`, and `onPostExecute` then calls
`setVisible(false)` on the whole section — which is the blank page.

| # | Gate | Where | Failure |
|---|------|-------|---------|
| 1 | Package must NOT be listed in `user_de_configured_apps` | Settings side, `doInBackground()` returns `null` on a hit | section hidden |
| 2 | A `userTable` row must exist for the package | PowerKeeper `getPowerSaveAppConfigure()` returns `-1` when `getId() < 0` | Settings receives `null` |
| 3 | `noRestrict` also requires a Doze exemption | `getInterfaceAppConfigureValue()` downgrades the policy otherwise | "Unlimited" bounces back to "Intelligent" |

Measured correlation: `uid=1000` core system apps hit gates 1 and 2 at the same time; other apps
usually only hit gate 1. Full reversing notes: [docs/root-cause.md](docs/root-cause.md).

## Approach

1. **Gate 1** — remove the package from `user_de_configured_apps` through PowerKeeper's own
   ContentProvider: `content://com.miui.powerkeeper.configure/SimpleSettings/misc`
   (`method=PUT_misc`, `arg=user_de_configured_apps`).
   Going through the provider (instead of writing SQLite directly) is required because PowerKeeper
   recomputes and overwrites that list on every start, while a provider write fires the
   `ContentObserver` and takes effect immediately.
2. **Gate 2** — insert a default `miuiAuto` row into `userTable`. Reading it back has no cache,
   so a direct SQLite write is fine.
3. **Gate 3** — when setting `noRestrict`, also run `cmd deviceidle whitelist +<pkg>`.

Because PowerKeeper recomputes the list and drops non-control `userTable` rows on restart,
the module ships a daemon that polls `pidof com.miui.powerkeeper` and replays the configuration
(and the user's per-app policies) whenever the PID changes.

## Install

```sh
# KernelSU
ksud module install hyperos_ppu-v1.0.0.zip
```

For Magisk / APatch, pick the zip in the manager. **Reboot once** afterwards so that `service.sh`
starts with the system.

## Usage

Open this module's **WebUI** from the KernelSU / Magisk module page:

- Header shows the ROM version, how many apps are still blank, and how many are unlocked
- Search by app name or package name; switch between `Blank` and `Unlocked`
- Icons are extracted from the APKs by `bin/icons.dex` and cached in `webroot/icons/`
  (real apps with icons first, overlay / RRO components without icons after)
- Toggle on the right unlocks that app's battery policy page
- Dropdown on the right sets the policy directly (Unlimited / Intelligent / Restrict background /
  Background timeout), effective immediately
- **Apply** writes the current selection to `config/unlock.list` and rebuilds the list
- **Reset** restores the system's original list

Afterwards, open **Settings → Apps → App info → Battery saver** — all options should be there.

### Performance

- `ppu.sh list` returns only blank-list and already-unlocked apps. Reads go straight to SQLite
  (`content call` costs ~1.1 s per call, SQLite ~32 ms), and the JSON is assembled by a single
  `awk` pass instead of one `fork` per package.
- The WebUI fetches everything with one shell call and renders the list in batches of 40 on scroll.
- Icons are 72 px PNGs, ~138 of them totalling ~700 KB, loaded lazily.

## CLI

```sh
P=/data/adb/modules/hyperos_ppu/bin/ppu.sh

sh $P status                         # status
sh $P list                           # app list JSON (blank + unlocked)
sh $P icons                          # rebuild icon cache
sh $P unlock com.miui.home           # unlock one app
sh $P lock   com.miui.home           # restore one app
sh $P set    com.miui.aod noRestrict # set policy directly
sh $P sync                           # rebuild list from config/unlock.list
sh $P restore                        # restore the original system list
```

Policy values: `noRestrict`, `miuiAuto`, `noBg`, `restrictBg`.

## Layout

```
.
├── module.prop
├── customize.sh        installer (backs up the baseline, keeps config on upgrade)
├── service.sh          boot replay + re-apply after PowerKeeper restarts
├── uninstall.sh        restores the original list on uninstall
├── bin/
│   ├── ppu.sh          core engine (status/list/icons/unlock/lock/set/sync/restore/backup)
│   ├── icons.dex       icon + label exporter (prebuilt, see src/)
│   └── sqlite3         static sqlite3 (arm64)
├── src/ppu/
│   └── IconDump.java   exporter source
├── webroot/
│   └── index.html      WebUI
├── tools/
│   ├── pack.py         build the Magisk / KernelSU module zip
│   └── build-dex.sh    compile IconDump.java into a dex
└── docs/
    └── root-cause.md   reversing notes
```

Generated at runtime (not committed): `webroot/icons/`, `config/list.orig`, `config/unlock.list`,
`config/policy.list`.

## Build

### Icon exporter

Needs JDK 17+ and the Android SDK (`d8` from `build-tools`, `android.jar` from `platforms`).

```sh
export ANDROID_JAR=$ANDROID_HOME/platforms/android-35/android.jar
export D8=$ANDROID_HOME/build-tools/35.0.0/d8
./tools/build-dex.sh
```

The output replaces `bin/icons.dex`.

> `IconDump` does not use an Android `Context`. It resolves `ApplicationInfo` through the `package`
> binder obtained from `ServiceManager`, then loads the APK's `Resources` via
> `AssetManager.addAssetPath` to read the label and icon. On this ROM both
> `ActivityThread.systemMain()` and `createSystemContext()` are unavailable, hence the detour.

### Module zip

```sh
python3 tools/pack.py
# -> dist/hyperos_ppu-v1.0.0.zip
```

Pushing a `v*` tag builds the zip in CI and attaches it to a GitHub release.

## Uninstall / rollback

Uninstalling the module runs `uninstall.sh`, which restores `user_de_configured_apps` from
`config/list.orig`.

Manual rollback:

```sh
sh /data/adb/modules/hyperos_ppu/bin/ppu.sh restore
```

## Limitations

- Targets the HyperOS / PowerKeeper stack only; AOSP and MIUI 12 or older are not supported.
- A system OTA may change the baseline. After a major update, hit **Reset** once and reconfigure.
- Be careful with "Restrict background" on `uid=1000` core system apps.
- Icons rely on the KernelSU WebUI serving the `webroot` subdirectories; if it does not, the UI
  falls back to letter placeholders automatically.
- `bin/sqlite3` and `bin/icons.dex` are prebuilt and arm64-only.

## Credits

- `bin/sqlite3` — SQLite 3.40.0 static aarch64 build from
  [rojenzaman/sqlite3-magisk-module](https://github.com/rojenzaman/sqlite3-magisk-module).
  SQLite itself is public domain.

## License

MIT — see [LICENSE](LICENSE).
