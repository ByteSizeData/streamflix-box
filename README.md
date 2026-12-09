# StreamFlix box update

Updates two apps on an Android TV box from a Windows PC on the same Wi-Fi:

- **StreamFlix**, to its newest release;
- **the clean home screen**, an Apple TV-style launcher with a dock of StreamFlix, Stremio and SmartTube.

It removes nothing, turns nothing off and leaves every other app, show and setting as it is. It works on an
NVIDIA SHIELD, a Fire TV, a Google TV or Chromecast with Google TV, and other Android TV boxes (Android 8 or
newer for the home screen, Android 7 for StreamFlix). It takes about five minutes.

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
TV boxes get StreamFlix for TV and the clean home screen, phones and tablets get StreamFlix for phones (their
debugging switch is under Settings > About phone > Build number, 7 taps, then Developer options).

## What it downloads

- `Update-Box.ps1` and `launcher.apk` from this repository's [latest release](https://github.com/ByteSizeData/streamflix-box/releases/latest),
  or `update-box.sh` from this repository on a Mac or phone;
- `streamflix-tv.apk` (or `streamflix-mobile.apk` for a phone) from StreamFlix's [latest release](https://github.com/ByteSizeData/streamflix/releases/latest), only when the device has an older StreamFlix or none;
- Android's platform-tools (`adb`) from Google (dl.google.com), once, when the computer has none (on a phone,
  Termux's `android-tools`). They are kept in `%LOCALAPPDATA%\StreamFlixBoxUpdate` on Windows,
  `~/Library/Caches/StreamFlixBoxUpdate` on a Mac and `~/.cache/streamflix-box-update` elsewhere, with a log of
  the last run (`last-run.txt`).

## What it does on the box

1. Installs StreamFlix over the old one when there is a newer release. Shows, sign-ins and settings stay.
2. Installs the clean home screen over the old one, checks that it starts, keeps its remote-button helper
   on if the box had it, and asks Android to make it the Home screen. If the box keeps its own home screen,
   the clean one stays in the Apps row. **A Fire TV always keeps Amazon's home screen** (Fire OS doesn't hand
   the Home button to another app): there the clean home screen is an app.
3. If StreamFlix or the home screen on the box came from somewhere else (signed by another key), it says so
   and leaves it alone: replacing it would mean uninstalling it, which loses its data.
4. Switches debugging off again on the box and checks it is closed, so nothing else on the Wi-Fi can reach
   it. Switch it on again next time.

After that, StreamFlix keeps itself up to date: run the line again only when the home screen changes.

## Licences

The clean home screen is the launcher of [CleanYourTV](https://github.com/Gathin23/cleanyourtv) (MIT licence),
built with one layout. Its licence and the notices for its font and icons are in [notices/](notices).
