# StreamFlix box update

Sets up an Android TV box from a Windows PC, a Mac or an Android phone on the same Wi-Fi:

- **StreamFlix**, to its newest release;
- **SmartTube**, to its newest stable release (from [its own GitHub](https://github.com/yuliskov/SmartTube));
- **the clean home screen**, an Apple TV-style launcher with a dock of StreamFlix, Stremio and SmartTube;
- **no more ads and bloat**: the box's sponsored rows, promos, auto-installs and telemetry are switched off,
  from this kit's list for that kind of box ([debloat/](debloat)).

Nothing is deleted. Switched-off apps are only disabled, the box keeps a note of exactly which ones, and the
undo line below switches them all back on. Shows, sign-ins and settings stay. It works on an NVIDIA SHIELD,
a Fire TV, a Google TV or Chromecast with Google TV, and other Android TV boxes (Android 8 or newer for the
home screen, Android 7 for StreamFlix). It takes about five minutes.

## 1. On the box: switch on debugging

**NVIDIA SHIELD**
- Settings > Device Preferences > About > select **Build** 7 times ("You are now a developer").
- Settings > Device Preferences > Developer options > **Network debugging**: On.
- The box's address: Settings > Device Preferences > About > Status > IP address.

**Fire TV**
- Settings > My Fire TV > About > select the device name 7 times.
- Settings > My Fire TV > Developer options > **ADB debugging**: On.
- The box's address: Settings > My Fire TV > About > Network > IP address.

**Google TV / Chromecast with Google TV**
- Settings > System > About > select **Android TV OS build** 7 times.
- Settings > System > Developer options > **USB debugging**: On. If it also has **Wireless debugging**,
  switch that on too: the update asks for its pairing code.
- The box's address: Settings > Network & Internet > your Wi-Fi > IP address.

**Other Android TV boxes**
- Settings > Device Preferences (or About) > select **Build** 7 times.
- Developer options > **USB debugging** (or ADB / Network debugging): On.
- The box's address: Settings > Network > your Wi-Fi.

Selecting "Build" 7 times is needed once per box; Developer options stays in the menu after that.

## 2. Run the line, from whatever you have with you

The computer or phone must be on the same Wi-Fi as the box. Type the box's address when asked (it looks like
192.168.1.50), then on the TV press **Allow** and tick "Always allow from this computer". No GitHub account.

**Windows PC**: open **PowerShell** (Start menu, type PowerShell) and paste:

```powershell
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'; $f = "$env:TEMP\Update-Box.ps1"; Invoke-WebRequest -UseBasicParsing https://github.com/ByteSizeData/streamflix-box/releases/latest/download/Update-Box.ps1 -OutFile $f; powershell -NoProfile -ExecutionPolicy Bypass -File $f
```

**Mac** (or a Linux PC): open **Terminal** (Spotlight, type Terminal) and paste:

```bash
f="$(mktemp)" && curl -fsSL https://raw.githubusercontent.com/ByteSizeData/streamflix-box/main/update-box.sh -o "$f" && bash "$f"
```

**Android phone or tablet**: install **Termux** (from [F-Droid](https://f-droid.org/packages/com.termux/) or
Google Play), open it and paste:

```bash
pkg install -y curl android-tools; f="$(mktemp)" && curl -fsSL https://raw.githubusercontent.com/ByteSizeData/streamflix-box/main/update-box.sh -o "$f" && bash "$f"
```

On a Mac or a phone you can type several addresses at once, separated by spaces, and it updates each in turn:
TV boxes get everything above, phones and tablets get only StreamFlix for phones (their debugging switch is
under Settings > About phone > Build number, 7 taps, then Developer options). Nothing is switched off on a
phone.

## Undo

To switch back on everything this kit switched off on a box (its own home screen included), run the same
line with `--undo` at the very end on a Mac or phone (`... && bash "$f" --undo`), or ` -Undo` at the very end
of the Windows line. Apps it installed stay; uninstall them from the box's Settings if you want.

To leave a part out, add `--skip-smarttube` or `--skip-debloat` the same way on a Mac or phone, or
`-SkipSmartTube` or `-NoDebloat` on Windows.

## What it downloads

- `Update-Box.ps1` and `launcher.apk` from this repository's [latest release](https://github.com/ByteSizeData/streamflix-box/releases/latest),
  or `update-box.sh` from this repository on a Mac or phone;
- `streamflix-tv.apk` (or `streamflix-mobile.apk` for a phone) from StreamFlix's [latest release](https://github.com/ByteSizeData/streamflix/releases/latest), only when the device has an older StreamFlix or none;
- SmartTube's stable `universal` APK from [SmartTube's latest release](https://github.com/yuliskov/SmartTube/releases/latest), only when the box has an older one or none;
- the switch-off list for the kind of box, from [debloat/](debloat) in this repository;
- Android's platform-tools (`adb`) from Google (dl.google.com), once, when the computer has none (on a phone,
  Termux's `android-tools`). They are kept in `%LOCALAPPDATA%\StreamFlixBoxUpdate` on Windows,
  `~/Library/Caches/StreamFlixBoxUpdate` on a Mac and `~/.cache/streamflix-box-update` elsewhere, with a log of
  the last run (`last-run.txt`).

## What it does on the box

1. Installs StreamFlix and SmartTube over the old ones when there is a newer release. Shows, sign-ins and
   settings stay. A SmartTube beta already on the box is left as it is.
2. Installs the clean home screen over the old one and keeps its remote-button helper on if the box had it.
3. Switches off the apps on the box's list: sponsored rows, promos, auto-installs, telemetry. It never
   touches core Android, the Play Store and its services, the setup wizard (which owns the Wi-Fi saved at
   setup), Chromecast, the Assistant, YouTube, Netflix, Prime Video or any home screen, and firmware updates
   stay on. If the box doesn't answer clearly which apps are home screens, nothing on the list is switched off.
   Each app is noted on the box before it is switched off, for the undo.
4. Checks the clean home screen starts and keeps running, then makes it the Home screen. On a SHIELD or another
   box with Google's Android TV home screen, that one only steps aside when it is switched off, so it is
   switched off then, and straight back on if Home still doesn't open the clean one (or if, on a later run, the
   clean one doesn't start). **A Fire TV, a Google TV and a box with its maker's own home screen keep theirs**
   for the Home button (switching those off isn't safe): there the clean home screen is an app.
5. If an app on the box came from somewhere else (signed by another key), it says so and leaves it alone:
   replacing it would mean uninstalling it, which loses its data.
6. Switches debugging off again on the box and checks it is closed, so nothing else on the Wi-Fi can reach
   it. Switch it on again next time.

After that, StreamFlix keeps itself up to date: run the line again when the home screen changes, or after a
firmware update (which can switch some apps back on).

## Licences

The clean home screen is the launcher of [CleanYourTV](https://github.com/Gathin23/cleanyourtv) (MIT licence),
built with one layout. Its licence and the notices for its font and icons are in [notices/](notices).
