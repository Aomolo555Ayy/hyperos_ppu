# Root cause analysis

Test device: Xiaomi 12S (mayfly), HyperOS 4 `OS4.0.31.0.XEOCNXM`, Android 17 (SDK 37),
KernelSU + LSPosed.
Analysed artifacts: `MIUISecurityCenter.apk`, `PowerKeeper.apk`.

## 1. Locating the activity

Tapping "Battery saver" in app info opens, per `dumpsys activity activities`:

```
topResumedActivity=ActivityRecord{... com.miui.securitycenter/com.miui.powercenter.legacypowerrank.PowerDetailActivity ...}
```

Intent extras: `package_name` (package), `uid`, `title`, `percent`.

Reproduce:

```sh
adb shell am start -n com.miui.securitycenter/com.miui.powercenter.legacypowerrank.PowerDetailActivity \
  --es package_name com.miui.home
# `am start` alone reproduces the blank page; pass the real UID too if you want the
# full menu logic. Check with `uiautomator dump` for the three policy rows.
```

## 2. Page structure

`PowerDetailActivity$PowerDetailFragment extends OS4PreferenceFragment`, built from
`R.xml.pc_power_usage_details`. Relevant preferences:

| key | type | meaning |
|-----|------|---------|
| `single_choice_preference_group` | PreferenceCategory | container of the policy block |
| `radiobutton_no_restrict` | SingleChoicePreference | Unlimited |
| `radiobutton_miui_auto` | SingleChoicePreference | Intelligent |
| `radiobutton_restrict_running` | SingleChoicePreference | Close after 10 min in background |
| `radiobutton_restrict_bg` | SingleChoicePreference | Restrict background |
| `config_description` | CommentPreference | footer description |

`V0()` only wires listeners, it does **not** control visibility. Visibility is driven by the
internal `AsyncTask b`:

```java
// PowerDetailActivity$b.onPostExecute
if (str == null) {
    powerDetailFragment.D.setVisible(false);   // D = single_choice_preference_group
    powerDetailFragment.I.setVisible(false);   // I = config_description
} else {
    powerDetailFragment.D.setVisible(true);
    powerDetailFragment.C = str;
    powerDetailFragment.f1(str);               // check the matching radio
}
```

So a blank page means `doInBackground()` returned `null`.

## 3. The three gates

### Gate 1 — `user_de_configured_apps`

```java
// PowerDetailActivity$b.doInBackground (from smali)
ContentResolver cr = ctx.getContentResolver();
Uri uri = Uri.parse("content://com.miui.powerkeeper.configure/SimpleSettings/misc");
Bundle b = cr.call(uri, "GET_misc", "user_de_configured_apps", null);
String v = (String) cl.e.f(b, "getPairValue", null, new Object[0]);   // reflective access
List<String> list = Arrays.asList(v.split(":"));
if (list != null && list.contains(pkg)) {
    return null;     // hit -> blank page
}
```

The list holds 352 entries, almost all overlay / RRO / system components. Comparing the
"blank group" against the list gives a **100% match**:

```
total in list: 352
com.miui.home: True         com.tencent.mm: False
com.android.systemui: True  com.coolapk.market: False
com.xiaomi.misettings: True com.android.camera: False
...
```

### Gate 2 — missing `userTable` row

After gate 1, PowerKeeper is asked for the current policy:

```java
// PowerDetailActivity$b.doInBackground (second half)
Bundle req = new Bundle();
req.putString("App", pkg);
req.putInt("UserId", userId);
Bundle resp = new Bundle();
IPowerKeeper pk = powerDetailFragment.E0();   // f22462x, from bindService
if (pk == null) return null;
if (pk.I0(req, resp) != 0) return null;       // I0 == getPowerSaveAppConfigure
return resp.getString("AppConfigure");
```

PowerKeeper side:

```java
// PowerSaveConfigureManager.getPowerSaveAppConfigure
UserConfigureHelper h = UserConfigureHelper.getUserConfigureHelperByPkg(ctx, userId, pkg);
if (h.getId() < 0) return -1;        // no row in userTable for this package
if (h.getBgControl() == null) return -1;
...
String v = getInterfaceConfigureValue(bg);
if (v == null) return -1;
bundle.putString("AppConfigure", v);
return 0;
```

Measured: the `uid=1000` group (settings / securitycenter / systemui / notification / aod /
misettings) has **no `userTable` row at all**, so removing them from the name list still leaves
the page blank. `com.miui.home` (10147), `com.google.android.gms` (10268) and
`com.miui.personalassistant` (10140) do have rows and recover immediately after the list edit.

> Seeding `userTable` alone does not help either — the two gates are ANDed.

### Gate 3 — `noRestrict` needs a Doze exemption

```java
// PowerSaveConfigureManager.getPowerSaveAppConfigure (further down)
if ("noRestrict".equals(bg)) {
    PowerManager pm = (PowerManager) ctx.getSystemService(PowerManager.class);
    if (!pm.isIgnoringBatteryOptimizations(pkg)) {
        Log.w(TAG, pkg + " not in doze whitelist, revert bgControl to miui_auto");
        bg = "miuiAuto";   // written back
    }
}
```

Setting `userTable.bgControl = 'noRestrict'` is therefore not enough — the UI still shows
"Intelligent" and the value gets rewritten. Additional step:

```sh
cmd deviceidle whitelist +<pkg>
```

## 4. Why the list gets overwritten

`PowerKeeperConfigureManager` (roughly lines 530~610) recomputes the list on init / sync:

```java
for (String p : packageUids.keySet()) {
    int uid = packageUids.get(p);
    if (isControlApp(uid)) {
        String head = PreSetGroup.isGroupUid(uid) ? PreSetGroup.getGroupHead(uid) : p;
        hashSet2.add(head);
        if (!pkgHasIcon(head)) {              // only icon-less components land in the list
            sb.append(p);
        }
    }
}
for (String p : PreSetApp.getPreSetAppMap().keySet()) {
    sb.append(p);                             // preset apps as well
}
SimpleSettings.Misc.putStringForUser(ctx, KEY_USER_DECONFIGURED_APPS, sb.toString(), userId);

// and delete every userTable row not in hashSet2
for (String p : hashSet) {
    if (!hashSet2.contains(p)) contentResolver.delete(UserConfigure.CONTENT_URI, "userId=? AND pkgName=?", ...);
}
```

Two consequences:

1. **Direct SQLite writes do not persist.** Killing PowerKeeper makes it recompute and overwrite.
   Measured: after writing 9874 bytes, `killall com.miui.powerkeeper` restores 9888.
2. **Seeded `userTable` rows get deleted.** Non-control apps (typically uid=1000 core components)
   are cleaned up during the recompute, which is why the daemon has to re-seed after a restart.

Hence the provider is mandatory:

```sh
# wrong: direct DB write, lost on process restart
sqlite3 user_configure.db "UPDATE misc SET value=readfile('new.txt') WHERE name='user_de_configured_apps';"

# right: through the provider, fires ContentObserver, effective immediately
content call --uri content://com.miui.powerkeeper.configure/SimpleSettings/misc \
  --method PUT_misc --arg user_de_configured_apps --extra "value:s:<payload>"
```

## 5. The colon trap in the `content` command

The value is colon-separated, and `adb shell content call --extra` parses bindings as
`key:type:value`, so a bare colon inside the payload breaks it:

```sh
content call ... --extra "value:s:com.a:com.b"       # [ERROR] Binding not well formed
content call ... --extra "value:s:com.a\:com.b"      # OK, actual value com.a:com.b
```

Escaping `:` as `\:` (`sed 's/:/\\:/g'`) is enough — no extra dex helper is needed to write a
10 KB list.

## 6. Read/write performance trade-off

| Operation | Method | Measured |
|-----------|--------|----------|
| read list (provider) | `content call GET_misc` | ~1100 ms (spawns a Java process) |
| read list (direct) | `sqlite3 db "SELECT value FROM misc ..."` | ~32 ms |
| write list (direct) | `sqlite3 UPDATE` | discarded, will be overwritten |
| write list (provider) | `content call PUT_misc` | ~1100 ms, but effective immediately |

So the rule is: **read via SQLite, write via provider**.

## 7. Verification checklist

```sh
M=/data/adb/modules/hyperos_ppu
P=$M/bin/ppu.sh

sh $P status                     # {"ok":true,...,"listCount":352,...}
sh $P list | head -c 200         # blank + unlocked arrays
sh $P unlock com.android.settings
# then open Settings -> App info -> Settings -> Battery saver, expect four options
sh $P restore                    # roll back
```

`uiautomator dump` containing `无限制 / 智能限制后台运行（推荐）/ 禁止后台运行`
means the page is restored; only the battery card without those three rows means it is blank.
