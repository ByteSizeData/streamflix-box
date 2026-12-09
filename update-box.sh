#!/usr/bin/env bash
# StreamFlix box update, for a Mac, an Android phone (in Termux) or a Linux PC.
#
# Over the home Wi-Fi (or a USB cable), on every Android device you point it at, it installs or updates:
#   - StreamFlix, always the newest release from github.com/ByteSizeData/streamflix:
#     the TV app on a TV box, the phone app on a phone or tablet;
#   - the clean home screen on a TV box, the newest launcher.apk from github.com/ByteSizeData/streamflix-box;
#   - SmartTube on a TV box, the newest stable release from github.com/yuliskov/SmartTube;
# and on a TV box it switches off the box's ads, promos and telemetry from this kit's list for that box
# (debloat/*.txt). Those apps are disabled, never deleted, and --undo switches them all back on.
# Update-Box.ps1 next to this file does the same from a Windows PC.
#
# Run it with the one line in the README, or:  bash update-box.sh [options]
# Options:
#   --box ADDRESS        a device's address, like 192.168.1.50 or 192.168.1.50:5555 (repeat for several)
#   --undo               switch back on everything this kit switched off on the box (nothing else changes)
#   --keep-debugging     leave each device's debugging switch on afterwards
#   --skip-streamflix    --skip-smarttube    --skip-launcher    --skip-debloat    --no-home
#                        leave that part out
#   --no-wake            don't wake the TV at the start
#   --launcher-apk FILE  install this launcher.apk instead of downloading the published one
#   --adb PATH           use this adb instead of finding or downloading one
#   --yes                don't ask before installing StreamFlix on a phone that doesn't have it

STREAMFLIX_REPO='ByteSizeData/streamflix'
KIT_REPO='ByteSizeData/streamflix-box'
KIT_RAW="https://raw.githubusercontent.com/$KIT_REPO/main"
SMARTTUBE_REPO='yuliskov/SmartTube'
TV_PKG='app.streamflix.tv'
TV_APK_NAME='streamflix-tv.apk'
PHONE_PKG='app.streamflix.mobile'
PHONE_APK_NAME='streamflix-mobile.apk'
LAUNCHER_PKG='com.gathin.tvhome'
LAUNCHER_HOME='com.gathin.tvhome/.MainActivity'
SMARTTUBE_PKG='org.smarttube.stable'
# On the box: what this kit switched off, one package a line, so --undo works from any computer
RECORD='/data/local/tmp/streamflix-box-disabled.txt'
UA='StreamFlix-box-update'

BOXES=()
UNDO=0
KEEP_DEBUGGING=0
SKIP_STREAMFLIX=0
SKIP_SMARTTUBE=0
SKIP_LAUNCHER=0
SKIP_DEBLOAT=0
NO_HOME=0
NO_WAKE=0
ASSUME_YES=0
LAUNCHER_APK=''
ADB="${ADB:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --box) BOXES+=("${2:-}"); shift ;;
        --undo) UNDO=1 ;;
        --keep-debugging) KEEP_DEBUGGING=1 ;;
        --skip-streamflix) SKIP_STREAMFLIX=1 ;;
        --skip-smarttube) SKIP_SMARTTUBE=1 ;;
        --skip-launcher) SKIP_LAUNCHER=1 ;;
        --skip-debloat) SKIP_DEBLOAT=1 ;;
        --no-home) NO_HOME=1 ;;
        --no-wake) NO_WAKE=1 ;;
        --yes) ASSUME_YES=1 ;;
        --launcher-apk) LAUNCHER_APK="${2:-}"; shift ;;
        --adb) ADB="${2:-}"; shift ;;
        -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1 (see --help)"; exit 2 ;;
    esac
    shift
done

if [ -t 1 ]; then
    C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_CYN=$'\033[36m'
    C_DIM=$'\033[2m'; C_B=$'\033[1m'; C_0=$'\033[0m'
else
    C_RED=''; C_GRN=''; C_YEL=''; C_CYN=''; C_DIM=''; C_B=''; C_0=''
fi

SUMMARY=()
DEV_LABEL='This computer'
say()  { printf '%s\n' "$*"; }
dim()  { printf '   %s%s%s\n' "$C_DIM" "$*" "$C_0"; }
step() { printf '\n%s== %s%s\n' "$C_CYN" "$*" "$C_0"; }
ok()   { printf '   %s%s%s\n' "$C_GRN" "$*" "$C_0"; SUMMARY+=("OK    $DEV_LABEL: $*"); }
note() { printf '   %s%s%s\n' "$C_YEL" "$*" "$C_0"; SUMMARY+=("NOTE  $DEV_LABEL: $*"); }
# ask: the answer comes from the keyboard even if this script itself was piped into bash
ask()  {
    local a=''
    printf '   %s%s%s ' "$C_B" "$1" "$C_0" >&2
    if [ -t 0 ]; then IFS= read -r a || a=''
    elif { IFS= read -r a </dev/tty; } 2>/dev/null; then :
    else IFS= read -r a || a=''
    fi
    printf '%s' "$a" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}
show_summary() {
    say ''
    say "${C_B}Summary${C_0}"
    if [ ${#SUMMARY[@]} -gt 0 ]; then
        for line in "${SUMMARY[@]}"; do say "  $line"; done
        [ -n "${WORK:-}" ] && printf '%s\n' "${SUMMARY[@]}" > "$WORK/last-run.txt" 2>/dev/null
    fi
    say ''
}
stop_all() {
    printf '\n%s%s%s\n' "$C_RED" "$*" "$C_0"
    SUMMARY+=("STOP  $*")
    show_summary
    say 'Nothing on any device was removed. You can run this again at any time.'
    exit 1
}
# limited SECONDS command...: runs it, but gives up after that many seconds (macOS has no `timeout`)
limited() {
    local secs="$1" p w rc
    shift
    "$@" & p=$!
    ( sleep "$secs"; kill "$p" ) >/dev/null 2>&1 & w=$!
    wait "$p" 2>/dev/null; rc=$?
    kill "$w" 2>/dev/null
    return $rc
}
# A connection this run opened is closed again on every way out, so a half-finished device is never left
# connected (a later run would otherwise find it already connected). If the device had already let this
# computer in, its debugging is switched off on the way out too.
OPENED=0
AUTHED=0
release_conn() {
    if [ "$AUTHED" = 1 ] && [ $KEEP_DEBUGGING -eq 0 ] && [ -n "$T" ]; then
        case "$T" in
            *:[0-9]*|*._adb-tls-connect._tcp*)
                limited 15 A -s "$T" shell 'settings put global adb_enabled 0; settings put global adb_wifi_enabled 0' >/dev/null 2>&1
                note "Stopped midway: debugging on $DEV_LABEL was switched off (check Developer options to be sure)." ;;
        esac
    fi
    if [ "$OPENED" = 1 ] && [ -n "$T" ]; then limited 15 A disconnect "$T" >/dev/null 2>&1; fi
    OPENED=0; AUTHED=0
}
trap 'trap "" INT TERM HUP; printf "\n"; release_conn; stop_all "Stopped."' INT TERM HUP

# ---------------------------------------------------------------- this computer or phone
OS="$(uname -s 2>/dev/null || echo unknown)"
if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux/files/usr ]; then
    PLATFORM=termux
elif [ "$OS" = Darwin ]; then
    PLATFORM=mac
elif [ "$OS" = Linux ]; then
    PLATFORM=linux
else
    case "$OS" in MINGW*|MSYS*|CYGWIN*) PLATFORM=windows ;; *) PLATFORM=other ;; esac
fi
if [ "$PLATFORM" = mac ]; then
    WORK="$HOME/Library/Caches/StreamFlixBoxUpdate"
else
    WORK="${XDG_CACHE_HOME:-$HOME/.cache}/streamflix-box-update"
fi
mkdir -p "$WORK" || stop_all "Could not make the folder $WORK."
command -v curl >/dev/null 2>&1 || stop_all 'This needs curl. In Termux: pkg install -y curl'

# fetch URL FILE: downloads to FILE.part first, so a broken download never looks like a finished one
fetch() {
    rm -f "$2.part"
    curl -fL --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 -sS -A "$UA" -o "$2.part" "$1" && mv -f "$2.part" "$2"
}

find_adb() {
    if [ -n "$ADB" ]; then
        command -v "$ADB" >/dev/null 2>&1 || [ -x "$ADB" ] || stop_all "There is no adb at $ADB."
        return
    fi
    if [ -x "$WORK/platform-tools/adb" ]; then ADB="$WORK/platform-tools/adb"; return; fi
    if command -v adb >/dev/null 2>&1; then ADB="$(command -v adb)"; return; fi
    local flavour
    case "$PLATFORM" in
        termux)
            say '   Installing adb in Termux (package android-tools), once...'
            pkg install -y android-tools >/dev/null 2>&1 || yes | pkg install android-tools >/dev/null 2>&1
            command -v adb >/dev/null 2>&1 || stop_all 'Could not install adb. In Termux run: pkg install -y android-tools'
            ADB="$(command -v adb)"; return ;;
        mac) flavour=darwin ;;
        linux)
            case "$(uname -m 2>/dev/null)" in
                x86_64|amd64) flavour=linux ;;
                *) stop_all 'Google only publishes adb for x86-64 Linux. Install adb with your package manager (for example: sudo apt install adb) and run this again.' ;;
            esac ;;
        windows) flavour=windows ;;
        *) stop_all "This kind of computer ($OS) isn't supported. Use a Mac, a Windows PC, a Linux PC or an Android phone with Termux." ;;
    esac
    command -v unzip >/dev/null 2>&1 || stop_all 'This needs unzip to unpack adb. Install unzip and run this again.'
    say '   Getting Android platform-tools (adb) from Google, once...'
    fetch "https://dl.google.com/android/repository/platform-tools-latest-$flavour.zip" "$WORK/platform-tools.zip" \
        || stop_all 'Could not get adb from Google. Check this computer is online and try again.'
    rm -rf "$WORK/platform-tools"
    (cd "$WORK" && unzip -q -o platform-tools.zip) || stop_all 'Could not unpack adb.'
    rm -f "$WORK/platform-tools.zip"
    if [ -x "$WORK/platform-tools/adb" ]; then ADB="$WORK/platform-tools/adb"
    elif [ -f "$WORK/platform-tools/adb.exe" ]; then ADB="$WORK/platform-tools/adb.exe"
    else stop_all 'Could not find adb in the download from Google.'
    fi
}

# A: adb with stdout and stderr together, carriage returns removed. stdin is closed so adb never swallows
# what the person types at the next question.
A() { "$ADB" "$@" </dev/null 2>&1 | tr -d '\r'; }
# S "command": a shell command on the current device ($T)
S() { "$ADB" -s "$T" shell "$1" </dev/null 2>&1 | tr -d '\r'; }

# ---------------------------------------------------------------- per device
T=''
connect_addr() {
    local a="$1" t out
    case "$a" in *:[0-9]*|*._tcp*) t="$a" ;; *) t="$a:5555" ;; esac
    out="$(A connect "$t")"
    case "$out" in
        *'failed to connect'*|*'cannot connect'*|*'unable to connect'*|*'cannot resolve'*) dim "$out"; return 1 ;;
        *'already connected to'*) T="$t"; return 0 ;;
        *'connected to'*|*'failed to authenticate'*) T="$t"; OPENED=1; return 0 ;;
    esac
    dim "$out"; return 1
}

pair_then_connect() {
    say '   Boxes and phones with "Wireless debugging" (Chromecast with Google TV, Google TV Streamer, Android 11+'
    say '   phones) need a pairing code: on that device open Developer options > Wireless debugging >'
    say '   Pair device with pairing code.'
    local pair_at code out conn
    pair_at="$(ask 'The address shown under the pairing code (like 192.168.1.50:37123), or Enter to skip this device:')"
    [ -n "$pair_at" ] || return 1
    code="$(ask 'The 6-digit pairing code:')"
    out="$(A pair "$pair_at" "$code")"
    case "$out" in *'Successfully paired'*) ;; *) note "Pairing did not work: $out"; return 1 ;; esac
    conn="$(ask 'Now the address on the Wireless debugging screen itself, under "IP address & Port":')"
    [ -n "$conn" ] && connect_addr "$conn"
}

wait_for_allow() {
    local i=0 s
    while [ $i -lt 60 ]; do
        s="$(A -s "$T" get-state)"
        [ "$s" = device ] && return 0
        [ $i -eq 0 ] && say "   ${C_B}On the TV or phone, press Allow (tick \"Always allow from this computer\").${C_0}"
        case "$s" in *offline*) A disconnect "$T" >/dev/null; A connect "$T" >/dev/null ;; esac
        sleep 2; i=$((i + 1))
    done
    return 1
}

version_of() { S "dumpsys package $1 | grep -m1 versionName" | sed -n 's/.*versionName=\([^[:space:]]*\).*/\1/p' | head -n 1; }
home_now() { S 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME | tail -n 1' | tr -d '[:space:]'; }

install_apk() {
    local out
    out="$(A -s "$T" install -r "$1")"
    case "$out" in
        *Success*) echo ok ;;
        *INSTALL_FAILED_UPDATE_INCOMPATIBLE*|*'signatures do not match'*) echo other-key ;;
        *INSTALL_FAILED_OLDER_SDK*) echo too-old ;;
        *INSTALL_FAILED_VERSION_DOWNGRADE*) echo newer ;;
        *) printf '   %s%s install said: %s%s\n' "$C_DIM" "$2" "$out" "$C_0" >&2; echo failed ;;
    esac
}

LATEST=''
LATEST_ASKED=0
ensure_latest() {   # sets LATEST (asked once per run, never in a subshell so the answer is kept)
    [ $LATEST_ASKED -eq 1 ] && return
    LATEST_ASKED=1
    LATEST="$(curl -fsS --connect-timeout 20 --speed-limit 1024 --speed-time 60 -A "$UA" "https://api.github.com/repos/$STREAMFLIX_REPO/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -n 1)"
    # GitHub's API allows few requests an hour per address: the release page's redirect names the tag too
    [ -n "$LATEST" ] || LATEST="$(curl -sS -o /dev/null -w '%{redirect_url}' --connect-timeout 20 --speed-limit 1024 --speed-time 60 \
        -A "$UA" "https://github.com/$STREAMFLIX_REPO/releases/latest" 2>/dev/null | sed -n 's#.*/releases/tag/v\{0,1\}\([A-Za-z0-9._-]*\)$#\1#p')"
    [ -n "$LATEST" ] || dim 'Could not ask GitHub for the newest version; installing the newest file anyway.'
}

# ensure_apk NAME: downloads that StreamFlix file fresh in this run (once), sets APK_PATH.
# Never reuses a file from an earlier run, which could be an older version.
TV_APK_DONE=0
PHONE_APK_DONE=0
APK_PATH=''
ensure_apk() {
    APK_PATH="$WORK/$1"
    if [ "$1" = "$TV_APK_NAME" ] && [ $TV_APK_DONE -eq 1 ]; then return 0; fi
    if [ "$1" = "$PHONE_APK_NAME" ] && [ $PHONE_APK_DONE -eq 1 ]; then return 0; fi
    rm -f "$APK_PATH"
    say "   Downloading StreamFlix ${LATEST}..."
    fetch "https://github.com/$STREAMFLIX_REPO/releases/latest/download/$1" "$APK_PATH" || return 1
    [ -s "$APK_PATH" ] || return 1
    if [ "$1" = "$TV_APK_NAME" ]; then TV_APK_DONE=1; else PHONE_APK_DONE=1; fi
}

do_streamflix() {   # $1 = tv or phone
    local pkg apk_name have latest result now
    if [ "$1" = tv ]; then pkg="$TV_PKG"; apk_name="$TV_APK_NAME"; else pkg="$PHONE_PKG"; apk_name="$PHONE_APK_NAME"; fi
    step "StreamFlix on $DEV_LABEL"
    have="$(version_of "$pkg")"
    ensure_latest
    latest="$LATEST"
    if [ "$SDK" -gt 0 ] && [ "$SDK" -lt 24 ]; then
        note "StreamFlix needs Android 7 or newer; this device has Android $RELEASE. Skipped."; return
    fi
    if [ -n "$have" ] && [ -n "$latest" ] && [ "$have" = "$latest" ]; then
        ok "StreamFlix is already the newest ($have)"; return
    fi
    if [ -z "$have" ] && [ "$1" = phone ] && [ $ASSUME_YES -eq 0 ]; then
        case "$(ask "StreamFlix isn't on $DEV_LABEL. Install it? [Y/n]")" in
            [nN]*) note 'StreamFlix not installed (you said no).'; return ;;
        esac
    fi
    ensure_apk "$apk_name" || { note 'StreamFlix could not be downloaded. Nothing was changed.'; return; }
    say '   Installing (StreamFlix closes for a moment; saved shows and settings stay)...'
    result="$(install_apk "$APK_PATH" StreamFlix)"
    case "$result" in
        ok) now="$(version_of "$pkg")"; [ -n "$now" ] || now="${latest:-the newest}"
            if [ -n "$have" ]; then ok "StreamFlix updated $have -> $now"; else ok "StreamFlix installed ($now)"; fi ;;
        other-key) note 'A StreamFlix from a different build is on this device, so it could not be updated. It was left alone: replacing it means uninstalling it, which loses its data.' ;;
        too-old) note "This device's Android is too old for StreamFlix. Skipped." ;;
        newer) ok "StreamFlix on the device ($have) is already newer than the release" ;;
        *) note 'StreamFlix could not be installed (see the line above). Nothing was removed.' ;;
    esac
}

LAUNCHER_READY=''
do_launcher() {
    local had_it a11y_before a11y_on result i
    step "Clean home screen on $DEV_LABEL"
    if [ -z "$LAUNCHER_READY" ]; then
        if [ -n "$LAUNCHER_APK" ]; then
            LAUNCHER_READY="$LAUNCHER_APK"
        else
            say '   Downloading the clean home screen...'
            if fetch "https://github.com/$KIT_REPO/releases/latest/download/launcher.apk" "$WORK/launcher.apk"; then
                LAUNCHER_READY="$WORK/launcher.apk"
            fi
        fi
    fi
    if [ -z "$LAUNCHER_READY" ] || [ ! -s "$LAUNCHER_READY" ]; then
        note 'The clean home screen could not be found or downloaded, so it was skipped.'; return
    fi
    if [ "$SDK" -gt 0 ] && [ "$SDK" -lt 26 ]; then
        note "The clean home screen needs Android 8 or newer; this box has Android $RELEASE. Skipped."; return
    fi
    had_it="$(version_of "$LAUNCHER_PKG")"
    # The remote-button helpers that are on now. Android drops the home screen's own helper from this list when
    # the app is updated (sometimes late), so it is read before the update and put back afterwards.
    a11y_before="$(S 'settings get secure enabled_accessibility_services')"
    a11y_on="$(S 'settings get secure accessibility_enabled')"
    case "$a11y_on" in 0|1) ;; *) a11y_on=1 ;; esac
    result="$(install_apk "$LAUNCHER_READY" 'Home screen')"
    case "$result" in
        ok) ;;
        other-key) note 'A clean home screen built on a different computer is on this box, so it could not be updated. It was left alone, and so was the Home button: replacing it means uninstalling it, which loses its data.'
            return ;;
        newer) ok 'The home screen on the box is already newer than this kit'; LAUNCHER_HERE=1; return ;;
        too-old) note "The clean home screen needs Android 8 or newer; this box has Android $RELEASE. Skipped."; return ;;
        *) note 'The clean home screen could not be installed (see the line above). Nothing was removed.'; return ;;
    esac
    # Stop the copy Android restarted mid-update, then put back a helper of the home screen's that the update
    # took off the list: cleared and written again, so Android starts the helpers anew. Checked twice.
    sleep 2
    S "am force-stop $LAUNCHER_PKG" >/dev/null
    case "$a11y_before" in
        *"$LAUNCHER_PKG/"*)
            case "$a11y_before" in
                *"'"*) ;;
                *)  for i in 1 2; do
                        sleep 2
                        if [ "$(S 'settings get secure enabled_accessibility_services')" != "$a11y_before" ]; then
                            S "settings put secure enabled_accessibility_services ''; settings put secure enabled_accessibility_services '$a11y_before'; settings put secure accessibility_enabled $a11y_on" >/dev/null
                        fi
                    done
                    if [ "$(S 'settings get secure enabled_accessibility_services')" = "$a11y_before" ]; then
                        ok 'Remote-button helpers kept on'
                    else
                        note 'A remote-button helper of the home screen is off now: switch it on in Settings > Accessibility.'
                    fi ;;
            esac ;;
    esac
    if [ -n "$had_it" ]; then ok 'Clean home screen updated'; else ok 'Clean home screen installed'; fi
    LAUNCHER_HERE=1
}

# launcher_runs: starts the clean home screen as a plain app and checks it is still running a few seconds
# later. A home screen that does not start, or does not stay running, is never made Home.
launcher_runs() {
    local start running i=0
    start="$(S "am start -n $LAUNCHER_HOME")"
    case "$start" in *Error*) return 1 ;; esac
    running=''
    while [ $i -lt 10 ] && [ -z "$running" ]; do sleep 1; running="$(S "pidof $LAUNCHER_PKG" | tr -d '[:space:]')"; i=$((i + 1)); done
    [ -n "$running" ] || return 1
    sleep 3
    [ -n "$(S "pidof $LAUNCHER_PKG" | tr -d '[:space:]')" ]
}

# ---------------------------------------------------------------- switching apps off (never deleting them)
# Package names go into shell commands on the box, so only plain names are ever used.
pkg_name_ok() { printf '%s\n' "$1" | grep -qE '^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$'; }
# Core Android and TV middleware: with one of these off, a box can stop booting. Never switched off, whatever
# a list says (the same rule as cleanyourtv's tools/disable.sh, CORE_RE and CORE_OK).
CORE_RE='^(android|android\.ext\.(services|shared)|com\.android\.sdksandbox|com\.android\.location\.fused|com\.android\.systemui|com\.android\.shell|com\.android\.phone|com\.android\.settings|com\.android\.tv\.settings|com\.(google\.)?android\.(permissioncontroller|packageinstaller|ext\.services|ext\.shared|modulemetadata)|com\.google\.android\.overlay\.modules.*|com\.android\.providers\..*|com\.cltv\.mal|com\.mediatek\.(tis|tv\.service|tv\.agent))$'
CORE_OK='^com\.android\.providers\.(calendar|contacts|userdictionary|blockednumber)$'
# Never switched off by a list, whatever it says (Update-Box.ps1 has the same set): the first-run wizard
# (switching it off can delete the Wi-Fi network saved at setup, and the box drops off the Wi-Fi), the apps this
# kit installs, the Play Store and its services, the phone remote, Chromecast, the Assistant, the keyboards,
# YouTube, Netflix, Live Channels, the screensavers, and the home screens, which only the Home step switches
# off, after the clean one is seen running. Firmware updaters stay on too: any name with a part starting "ota" or
# "fota" (com.nvidia.ota, com.droidlogic.otaupgrade), or containing "updat" or "upgrad", in any case
# (com.amazon.tv.forcedotaupdater.v2). Update-Box.ps1 uses the same rule.
NEVER=' com.google.android.tungsten.setupwraith com.gathin.tvhome app.streamflix.tv app.streamflix.mobile org.smarttube.stable org.smarttube.beta com.android.vending com.google.android.gms com.google.android.gsf com.google.android.tvrecommendations com.google.android.tvlauncher com.google.android.apps.tv.launcherx com.amazon.tv.launcher com.google.android.katniss com.google.android.speech.pumpkin com.google.android.apps.mediashell com.google.android.tv.remote.service com.nvidia.shield.remote.server com.google.android.youtube.tv com.netflix.ninja com.google.android.tv com.google.android.backdrop com.android.dreams.basic com.google.android.leanback.ime com.google.android.inputmethod.latin com.amazon.tv.ime '
never_off() {
    case "$NEVER" in *" $1 "*) return 0 ;; esac
    printf '%s\n' "$1" | grep -qiE '(^|\.)f?ota|updat|upgrad'
}
# home_pkgs: every app that is a home screen on this box, and the one that was Home before this run. A list
# never switches these off (the box could be left with no Home); only the Home step does, for the stock one.
# Fails (returns 1) unless the box answered in full: the query ran to its end marker, said 0, and listed as many
# home screens as it said it found ("N activities found:"). A list is never used without that: see do_debloat.
home_pkgs() {
    home_list || return 1
    printf '%s\n' "${HOME_BEFORE%%/*}"
}
# home_list: the apps the box lists as (switched-on) home screens right now, under the same rule
home_list() {
    local q n c
    q="$(S 'cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>&1; echo qa-rc:$?' \
        | tr -d '\r ')"
    [ "$(printf '%s\n' "$q" | grep -v '^$' | tail -n 1)" = qa-rc:0 ] || return 1
    # (A working box always has a home screen, if only Settings' fallback one: "No activities found" is no answer.)
    n="$(printf '%s\n' "$q" | sed -n 's/^\([0-9][0-9]*\)activitiesfound:.*/\1/p' | head -n 1)"
    [ -n "$n" ] && [ "$n" -gt 0 ] || return 1
    c="$(printf '%s\n' "$q" | grep -c '^[A-Za-z_][A-Za-z0-9_.]*/')"
    [ "$c" -eq "$n" ] || return 1
    printf '%s\n' "$q" | sed -n 's#^\([A-Za-z_][A-Za-z0-9_.]*\)/.*#\1#p'
}

# Packages are asked about for the box's main user: on Android 14, pm otherwise merges every user's answer.
# pm_list [-d]: the box's packages (or only its switched-off ones) for its main user, as pm prints them, with an
# end marker "pm-rc:N" (pm's exit code) as the last line, so a reply cut off by a dropped connection is never
# mistaken for an empty list
pm_list() { S "pm list packages ${1:+$1 }--user 0 2>/dev/null; echo pm-rc:\$?" | tr -d '\r '; }
# installed_answered RAW: a real list of installed apps (every box has some, so an empty one means no answer)
installed_answered() { pm_answered "$1" && printf '%s\n' "$1" | grep -q '^package:'; }
# pm_answered RAW: pm really ran to the end and answered: the end marker is there, and pm either said 0 or
# listed packages. Other lines (an old box's linker warnings) don't matter.
pm_answered() {
    local last
    last="$(printf '%s\n' "$1" | grep -v '^$' | tail -n 1)"
    case "$last" in pm-rc:0) return 0 ;; pm-rc:*) printf '%s\n' "$1" | grep -q '^package:' ;; *) return 1 ;; esac
}
pkgs_of() { printf '%s\n' "$1" | sed -n 's/^package://p'; }
# is_disabled PKG: true when it is off, and also when the box didn't answer (so nothing is ever taken off the
# record, or switched off again, on a guess)
is_disabled() {
    local raw
    raw="$(pm_list -d)"
    pm_answered "$raw" || return 0
    printf '%s\n' "$raw" | grep -qx "package:$1"
}
# in_chunks TEMPLATE PKG...: runs TEMPLATE on the box for each package, with PKG_ standing for the package, a
# few packages per command (old adbd refuses a shell command over 4 KB). Prints what the box answered.
in_chunks() {
    local tpl="$1" cmd='' p; shift
    for p in "$@"; do
        cmd="$cmd ${tpl//PKG_/$p};"
        if [ ${#cmd} -gt 2000 ]; then S "$cmd"; cmd=''; fi
    done
    [ -z "$cmd" ] || S "$cmd"
}
# disable_pkgs PKG...: notes each one on the record on the box and only then switches it off, in the same box
# command, so nothing this kit switches off is ever missing from the record. Prints each package now off, and
# "?PKG" for one it can't be sure about. Packages the check shows still on are taken off the record again only
# when pm said it had finished with every one of them (a dis-rc line each): if a reply was cut off, the box's
# shell may still be working through the rest, switching apps off and adding them to the record, and the record
# is not rewritten under it. Unsure ones stay on the record (switching an app that is on back on does no harm).
disable_pkgs() {
    local p raw done_ all=1
    [ $# -gt 0 ] || return 0
    done_="$(in_chunks "echo PKG_ >> $RECORD && pm disable-user --user 0 PKG_ >/dev/null 2>&1; echo dis-rc:PKG_:\$?" "$@" \
        | tr -d '\r ')"
    for p in "$@"; do printf '%s\n' "$done_" | grep -q "^dis-rc:$p:" || all=0; done
    raw="$(pm_list -d)"
    if ! pm_answered "$raw"; then printf '?%s\n' "$@"; return 0; fi
    for p in "$@"; do
        if printf '%s\n' "$raw" | grep -qx "package:$p"; then printf '%s\n' "$p"
        elif [ $all -eq 1 ]; then unrecord "$p"
        else printf '?%s\n' "$p"; fi
    done
}
# enable_pkgs PKG...: switches them back on (the record is left as it is; callers update it).
enable_pkgs() { [ $# -eq 0 ] || in_chunks 'pm enable --user 0 PKG_ >/dev/null 2>&1' "$@" >/dev/null; }
# unrecord PKG: takes one package off the record on the box. The record is only replaced by a copy that is
# exactly one package shorter (per line of it), so a failed grep or a full disk never loses the record. Nothing
# is taken off once a switch-off this run wasn't confirmed (RECORD_BUSY): the box may still be adding to it.
unrecord() {
    [ "${RECORD_BUSY:-0}" -eq 0 ] || return 0
    S "[ -f $RECORD ] || exit 0; n=\$(grep -c -x -F $1 $RECORD); t=\$(wc -l < $RECORD); grep -v -x -F $1 $RECORD > $RECORD.tmp; rc=\$?; if [ \$rc -le 1 ] && [ \$(wc -l < $RECORD.tmp) -eq \$((t - n)) ]; then mv $RECORD.tmp $RECORD; else rm -f $RECORD.tmp; fi; [ -s $RECORD ] || rm -f $RECORD" >/dev/null
}

# box_type: which of the kit's lists fits this box (debloat/<type>.txt), read once per box by read_box_type
box_type() { echo "$BOX_TYPE"; }
read_box_type() {
    local r try
    if [ $IS_FIRE -eq 1 ]; then echo firetv; return; fi
    case "$DEV_MAKER" in *[Nn][Vv][Ii][Dd][Ii][Aa]*) echo shield; return ;; esac
    # Google TV has Google's newer home screen. If the reply is cut off before its end marker twice, the kind is
    # "unknown": no list is used and Home is left alone (see do_debloat and do_home).
    for try in 1 2; do
        [ $try -eq 1 ] || sleep 3
        r="$(S 'pm path com.google.android.apps.tv.launcherx 2>/dev/null; echo pp-end' | tr -d ' ')"
        case "$r" in
            *pp-end*) case "$r" in *package:*) echo googletv ;; *) echo androidtv ;; esac; return ;;
        esac
    done
    echo unknown
}
# stock_launcher: the box's own home screen, which steps aside for the clean one only when it is switched off.
# Only the standard Android TV home screen, and only when it was Home before this run. Fire TV's and Google
# TV's are never touched (with Google TV's off, Android can fall back to the setup wizard's recovery screen,
# which crash-loops the system). A vendor home screen (PatchWall, Droidlogic and so on) is left alone too.
stock_launcher() {
    case "$(box_type)" in
        shield|androidtv)
            case "$HOME_BEFORE" in com.google.android.tvlauncher/*) echo com.google.android.tvlauncher ;; esac ;;
    esac
}

do_debloat() {
    local type list code pkgs bad core installed disabled homes p todo='' off n=0 failed='' unsure='' already=0 kept=''
    type="$(box_type)"
    step "Switching off ads and bloat on $DEV_LABEL"
    if [ "$type" = unknown ]; then
        note "Could not tell what kind of box this is (the connection dropped?), so nothing was switched off. Run this again."
        return
    fi
    list="$WORK/debloat-$type.txt"
    rm -f "$list" "$list.part"
    code="$(curl -sS -L --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 -A "$UA" -o "$list.part" -w '%{http_code}' \
        "$KIT_RAW/debloat/$type.txt" 2>/dev/null)"
    case "$code" in
        200) mv -f "$list.part" "$list" ;;
        404) note "There is no switch-off list for this kind of box ($type) yet, so nothing was switched off."; return ;;
        *)   note "The switch-off list could not be downloaded (no connection?), so nothing was switched off. Run this again to finish."
             return ;;
    esac
    # One package a line, # comments; Windows line endings and a BOM are tolerated.
    pkgs="$(LC_ALL=C awk 'NR==1{sub(/^\357\273\277/,"")} {sub(/\r$/,""); print}' "$list" \
        | grep -vE '^[[:space:]]*(#|$)' | sed -E 's/[[:space:]]+#.*$//' | awk '{print $1}')"
    bad="$(printf '%s\n' "$pkgs" | grep -vE '^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' | grep -v '^$')"
    core="$(printf '%s\n' "$pkgs" | grep -E "$CORE_RE" | grep -vE "$CORE_OK")"
    if [ -n "$bad" ] || [ -n "$core" ]; then
        note "The $type list has entries this script won't use ($(printf '%s ' $bad $core)), so nothing was switched off."; return
    fi
    installed="$(pm_list '')"
    disabled="$(pm_list -d)"
    if ! installed_answered "$installed" || ! pm_answered "$disabled"; then
        note "The box didn't answer, so nothing was switched off. Run this again."; return
    fi
    installed="$(pkgs_of "$installed")"
    disabled="$(pkgs_of "$disabled")"
    if ! homes="$(home_pkgs)"; then
        # Without knowing every home screen, a list could switch off the one the box needs: nothing is touched.
        note "The box didn't say which apps are home screens (an older Android, or the connection dropped), so nothing was switched off, to be safe."
        return
    fi
    for p in $pkgs; do
        never_off "$p" && continue
        printf '%s\n' "$installed" | grep -qx "$p" || continue
        if printf '%s\n' "$disabled" | grep -qx "$p"; then already=$((already + 1)); continue; fi
        if printf '%s\n' "$homes" | grep -qx "$p"; then kept="$kept $p"; continue; fi
        todo="$todo $p"
    done
    [ -z "$kept" ] || note "Kept on because they are home screens:$kept"
    if [ -z "$todo" ]; then
        if [ $already -gt 0 ]; then ok 'Ads and bloat were already switched off'
        else ok "Nothing on the $type list needs switching off on this box"; fi
        return
    fi
    # shellcheck disable=SC2086
    off="$(disable_pkgs $todo)"
    if printf '%s\n' "$off" | grep -q '^?'; then RECORD_BUSY=1; fi
    for p in $todo; do
        if printf '%s\n' "$off" | grep -qx "$p"; then n=$((n + 1))
        elif printf '%s\n' "$off" | grep -qx "?$p"; then unsure="$unsure $p"
        else failed="$failed $p"; fi
    done
    if [ $n -eq 1 ]; then ok "Switched off 1 app (ads, promos, telemetry). Nothing was deleted: --undo switches it back on."
    elif [ $n -gt 1 ]; then ok "Switched off $n apps (ads, promos, telemetry). Nothing was deleted: --undo switches them back on."; fi
    [ -z "$unsure" ] || note "The box didn't confirm these:$unsure. They are noted on the box, so the undo line can switch them back on; running this again finishes them."
    [ -z "$failed" ] || note "These stayed on (Android would not switch them off):$failed"
}

# clean_is_candidate: the clean home screen is among the box's Home apps (so a "which home screen?" chooser
# would offer it)
clean_is_candidate() {
    S 'cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME' \
        | tr -d '\r ' | grep -q "^$LAUNCHER_PKG/"
}
# home_back_as_before: Home set back to what it was before this run (only a plain component name is used)
home_back_as_before() {
    case "$HOME_BEFORE" in
        "$LAUNCHER_PKG"/*|android/*|*[!A-Za-z0-9._/\$]*) ;;
        [A-Za-z]*/?*) S "cmd package set-home-activity --user 0 '$HOME_BEFORE'" >/dev/null ;;
    esac
}

# stock_home_confirm: (the clean home screen didn't start) Home set to Google's Android TV home screen, and
# checked: if the box doesn't confirm it, debugging is left on so another run can fix the Home button
stock_home_confirm() {
    home_to_stock
    case "$(home_now)" in
        com.google.android.tvlauncher/*)
            note "The clean home screen did not start, so the Home button opens the box's own home screen again." ;;
        *)  HOME_UNSURE=1
            note "The clean home screen did not start, and the box didn't confirm the Home button opens its own home screen. Debugging was left on: run this again to fix the Home button." ;;
    esac
}
# home_to_stock: Home set to the standard Android TV home screen, by its component as Android lists it (asked
# twice), or by its usual name if the box doesn't answer
home_to_stock() {
    local comp try
    for try in 1 2; do
        [ $try -eq 1 ] || sleep 3
        comp="$(S 'cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME' \
            | tr -d '\r ' | grep '^com\.google\.android\.tvlauncher/' | head -n 1)"
        [ -z "$comp" ] || break
    done
    case "$comp" in
        *[!A-Za-z0-9._/\$]*|'') comp='com.google.android.tvlauncher/.MainActivity' ;;
    esac
    S "cmd package set-home-activity --user 0 '$comp'" >/dev/null
}

do_home() {
    local set_out home_after stock off
    step "Home button on $DEV_LABEL"
    S 'input keyevent KEYCODE_WAKEUP' >/dev/null
    if ! launcher_runs; then
        # If an earlier run handed Home to the clean home screen, the box's own one is off: with the clean one
        # not starting, the box would have no working Home. What the box has now decides (asked twice):
        # - another switched-on home screen (Projectivy, a maker's launcher): Home works with it, so nothing is
        #   switched on; a Google home screen its owner switched off stays off.
        # - none: Google's Android TV home screen comes back on.
        # - the box can't say: it comes back on if the record shows this kit switched it off (a full line of it,
        #   even in a reply cut off after it); otherwise debugging is left on so this can be run again.
        # It comes off the record only once it really is back on.
        local rescue=0 rec others try answered=0
        for try in 1 2; do
            [ $try -eq 1 ] || sleep 3
            if others="$(home_list)"; then answered=1; break; fi
        done
        if [ $answered -eq 1 ]; then
            others="$(printf '%s\n' "$others" | grep -v -x -e "$LAUNCHER_PKG" -e com.android.settings -e com.android.tv.settings \
                -e com.google.android.tungsten.setupwraith -e com.google.android.setupwizard -e com.android.provision | sort -u)"
            if [ "$others" = com.google.android.tvlauncher ]; then
                # Google's own home screen is on and the only other one: Home goes back to it
                stock_home_confirm; S 'input keyevent KEYCODE_HOME' >/dev/null; return
            elif [ -n "$others" ]; then
                note "The clean home screen did not start. The Home button opens $(printf '%s' "$others" | head -n 1) (if the box asks, pick it, then \"Always\")."
                S 'input keyevent KEYCODE_HOME' >/dev/null; return
            fi
            rescue=1
        else
            for try in 1 2; do
                [ $try -eq 1 ] || sleep 3
                rec="$(S "cat $RECORD 2>/dev/null; echo rec-end" | tr -d '\r ' | grep -v '^$')"
                # every line but the last is complete, whether the last is rec-end or a cut-off one
                if printf '%s\n' "$rec" | sed '$d' | grep -qx com.google.android.tvlauncher; then rescue=1; break; fi
                [ "$(printf '%s\n' "$rec" | tail -n 1)" = rec-end ] && break
            done
            if [ $rescue -eq 0 ]; then
                HOME_UNSURE=1
                note "The clean home screen did not start, and the box didn't answer which home screens it has (the connection dropped?). Debugging was left on: run this again to fix the Home button."
                return
            fi
        fi
        # Here rescue is 1: no other home screen, or the record shows this kit switched Google's off
        if is_disabled com.google.android.tvlauncher; then
            enable_pkgs com.google.android.tvlauncher
            if is_disabled com.google.android.tvlauncher; then
                HOME_UNSURE=1
                note "The clean home screen did not start, and the box's own home screen would not switch back on. Debugging was left on: run the undo line, or ask for help."
            else
                unrecord com.google.android.tvlauncher
                stock_home_confirm
            fi
        elif pm_list '' | grep -qx package:com.google.android.tvlauncher; then
            stock_home_confirm
        else
            HOME_UNSURE=1
            note "The clean home screen did not start, and this box has no other home screen. Debugging was left on: run this again, or ask for help."
        fi
        S 'input keyevent KEYCODE_HOME' >/dev/null; return
    fi
    S "pm grant $LAUNCHER_PKG android.permission.ACCESS_FINE_LOCATION 2>/dev/null; cmd package compile -m speed -f $LAUNCHER_PKG" >/dev/null
    if [ $IS_FIRE -eq 1 ]; then
        note "Fire TV keeps Amazon's home screen for the Home button. The clean home screen is in Your Apps & Channels."
        S 'input keyevent KEYCODE_HOME' >/dev/null; return
    fi
    case "$(box_type)" in
        googletv)
            note "Google TV keeps Google's home screen for the Home button (switching it off isn't safe there). The clean home screen is in Apps."
            S 'input keyevent KEYCODE_HOME' >/dev/null; return ;;
        unknown)
            note "Could not tell what kind of box this is (the connection dropped?), so the Home button was left as it was. Run this again."
            S 'input keyevent KEYCODE_HOME' >/dev/null; return ;;
    esac
    if [ $NO_HOME -eq 1 ]; then note 'Home button left as it was (--no-home).'; return; fi
    # A box whose Home was another maker's home screen (PatchWall, a Droidlogic or vendor launcher) keeps it:
    # those often also run the TV inputs and the remote's own buttons.
    case "$HOME_BEFORE" in
        "$LAUNCHER_PKG"/*|com.google.android.tvlauncher/*|android|android/*|*/*FallbackHome|'') ;;
        *)  note "This box's own home screen (${HOME_BEFORE%%/*}) stays on the Home button. The clean one is installed and opens from Apps."
            S 'input keyevent KEYCODE_HOME' >/dev/null; return ;;
    esac
    set_out="$(S "cmd package set-home-activity --user 0 $LAUNCHER_HOME")"
    home_after="$(home_now)"
    case "$home_after" in
        "$LAUNCHER_PKG"/*) ok 'The Home button opens the clean home screen'; S 'input keyevent KEYCODE_HOME' >/dev/null; return ;;
    esac
    # The box's own home screen still wins: on Android TV boxes it only steps aside when it is switched off.
    # It is switched off only now, after the clean one was seen running, and Home is set after that (Android
    # forgets the choice when the set of home screens changes).
    stock="$(stock_launcher)"
    if [ -n "$stock" ] && [ $SKIP_DEBLOAT -eq 0 ] && ! is_disabled "$stock"; then
        off="$(disable_pkgs "$stock")"
        case "$off" in '?'*) RECORD_BUSY=1 ;; esac
        if [ -z "$off" ]; then
            # The box answered and it is still on: Android would not switch it off. Nothing changed.
            home_back_as_before
            note "The box's own home screen could not be switched off, so it stays on the Home button. The clean one is installed and opens from Apps."
            S 'input keyevent KEYCODE_HOME' >/dev/null; return
        fi
        # Off, or the box didn't answer the check ("?"): either way Home is checked, and rolled back if needed.
        set_out="$(S "cmd package set-home-activity --user 0 $LAUNCHER_HOME")"
        home_after="$(home_now)"
        case "$home_after" in
            "$LAUNCHER_PKG"/*)
                ok "The Home button opens the clean home screen (the box's own home screen is switched off; the undo line brings it back)"
                S 'input keyevent KEYCODE_HOME' >/dev/null; return ;;
            android|android/*)
                case "$set_out" in
                    *Success*) if clean_is_candidate; then
                            note 'Pressing Home may ask which home screen to use the first time: pick the clean one, then "Always".'
                            S 'input keyevent KEYCODE_HOME' >/dev/null; return
                        fi ;;
                esac ;;
        esac
        # Anything else: the box's own home screen goes straight back on, off the record once it really is back
        # on, and Home as before. If the box never confirmed pm had finished switching it off ("?"), it stays on
        # the record: a slow pm could still land after this, and the undo line must be able to bring it back.
        enable_pkgs "$stock"
        if is_disabled "$stock"; then
            note "The box's own home screen didn't hand over, and Android would not switch it back on. Run the undo line to try again (it is noted on the box)."
        else
            case "$off" in '?'*) ;; *) unrecord "$stock" ;; esac
            home_back_as_before
            note "The box's own home screen didn't hand over, so it was switched back on and Home was left as it was. The clean one is in Apps."
        fi
        S 'input keyevent KEYCODE_HOME' >/dev/null; return
    fi
    case "$home_after/$set_out" in
        android/*Success*)
            if clean_is_candidate; then
                note 'Pressing Home may ask which home screen to use the first time: pick the clean one, then "Always".'
            else
                home_back_as_before
                note "This box keeps its own home screen for the Home button. The clean one is installed and opens from Apps."
            fi ;;
        *)  home_back_as_before
            note "This box keeps its own home screen for the Home button. The clean one is installed and opens from Apps." ;;
    esac
    S 'input keyevent KEYCODE_HOME' >/dev/null
}

# --undo: everything this kit switched off on the box goes back on, from the record on the box itself. Nothing
# is installed or uninstalled. Apps no longer on the box are dropped from the record; any that stay off are
# kept on it, so the undo can be run again.
do_undo() {
    local rec p pkgs='' failed='' back='' gone='' raw installed
    step "Switching back on what this kit switched off on $DEV_LABEL"
    rec="$(S "cat $RECORD 2>/dev/null; echo rec-end" | tr -d '\r ')"
    installed="$(pm_list '')"
    if [ "$(printf '%s\n' "$rec" | grep -v '^$' | tail -n 1)" != rec-end ] || ! installed_answered "$installed"; then
        note "The box didn't answer, so nothing was changed. Run the undo again."; return
    fi
    installed="$(pkgs_of "$installed")"
    for p in $rec; do
        pkg_name_ok "$p" || continue
        case " $pkgs $gone " in *" $p "*) continue ;; esac
        if printf '%s\n' "$installed" | grep -qx "$p"; then pkgs="$pkgs $p"; else gone="$gone $p"; fi
    done
    if [ -z "$pkgs" ]; then
        # Only apps that are no longer on the box were noted: the note is done with
        [ -z "$gone" ] || S "rm -f $RECORD" >/dev/null
        ok 'Nothing to switch back on: this kit has not switched anything off here.'; return
    fi
    # shellcheck disable=SC2086
    enable_pkgs $pkgs
    raw="$(pm_list -d)"
    if ! pm_answered "$raw"; then
        note "The apps were switched back on, but the box didn't answer the check afterwards. The note on the box was kept: run the undo again to check."
        return
    fi
    for p in $pkgs; do
        if printf '%s\n' "$raw" | grep -qx "package:$p"; then failed="$failed $p"; else back="$back $p"; fi
    done
    [ -z "$back" ] || ok "Switched back on:$back"
    if [ -z "$failed" ]; then
        S "rm -f $RECORD" >/dev/null
    else
        S "printf '%s\\n'$failed > $RECORD" >/dev/null
        note "These stayed off:$failed. They are still noted on the box, so running the undo again tries them again."
    fi
    case " $back " in
        *' com.google.android.tvlauncher '*)
            case "$(home_now)" in com.google.android.tvlauncher/*) ;; *) home_to_stock ;; esac
            case "$(home_now)" in
                com.google.android.tvlauncher/*) ok "The Home button opens the box's own home screen again" ;;
                *) note "If Home still opens the clean home screen, pick the box's own one when Android asks." ;;
            esac ;;
    esac
}

SMARTTUBE_URLS=''   # the stable APKs of the newest SmartTube release that has any, one address a line
SMARTTUBE_VER=''
SMARTTUBE_ASKED=0
SMARTTUBE_GOT=''    # the APK files downloaded in this run (a file from an earlier run is never reused)
# smarttube_release: the newest SmartTube release that has stable APKs, from its own GitHub. GitHub's API is
# asked first (it lists recent releases, so a release with no files is passed over); it allows 60 questions an
# hour from one address, so when it refuses, the page GitHub lists the newest release's files on is read.
smarttube_release() {
    local json urls tag dir st="https://github.com/$SMARTTUBE_REPO/releases/download/"
    [ $SMARTTUBE_ASKED -eq 1 ] && return
    SMARTTUBE_ASKED=1
    json="$(curl -fsS --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 -A "$UA" \
        "https://api.github.com/repos/$SMARTTUBE_REPO/releases?per_page=30" 2>/dev/null)"
    urls="$(printf '%s\n' "$json" | grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*"' \
        | sed 's/.*"\(https:[^"]*\)"$/\1/')"
    if ! printf '%s\n' "$urls" | grep -q '/SmartTube_stable_'; then
        tag="$(curl -sS -o /dev/null -w '%{redirect_url}' --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 -A "$UA" \
            "https://github.com/$SMARTTUBE_REPO/releases/latest" 2>/dev/null \
            | sed -n 's#^https://github.com/[^/]*/[^/]*/releases/tag/\([A-Za-z0-9._-]*\)$#\1#p')"
        [ -z "$tag" ] || urls="$(curl -fsS --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 -A "$UA" \
            "https://github.com/$SMARTTUBE_REPO/releases/expanded_assets/$tag" 2>/dev/null \
            | grep -o "href=\"/$SMARTTUBE_REPO/releases/download/[^\"]*\"" | sed 's#^href="#https://github.com#; s#"$##')"
    fi
    # Only SmartTube's own stable APKs, from SmartTube's own releases (newest first)
    urls="$(printf '%s\n' "$urls" | grep -F "$st" \
        | grep -E '/releases/download/[A-Za-z0-9._-]+/SmartTube_stable_[0-9][0-9.]*_[A-Za-z0-9_-]+\.apk$')"
    dir="$(printf '%s\n' "$urls" | head -n 1 | sed 's#/[^/]*$##')"
    [ -n "$dir" ] || return 0
    SMARTTUBE_URLS="$(printf '%s\n' "$urls" | grep -F "$dir/")"
    # The version is the file name's middle part (SmartTube_stable_32.80_universal.apk -> 32.80), which is
    # what the app reports as its versionName
    SMARTTUBE_VER="$(printf '%s\n' "$SMARTTUBE_URLS" | head -n 1 | sed -n 's#.*/SmartTube_stable_\([0-9][0-9.]*\)_[^/]*\.apk$#\1#p')"
}
# smarttube_url_for_box: the universal APK, or, when a release has none, the one for this box's processor
smarttube_url_for_box() {
    local u a abi
    u="$(printf '%s\n' "$SMARTTUBE_URLS" | grep '_universal\.apk$' | head -n 1)"
    if [ -z "$u" ]; then
        abi="$(S 'getprop ro.product.cpu.abi' | tr -d '\r ')"
        case "$abi" in
            arm64-v8a) set -- arm64-v8a armeabi-v7a ;;
            armeabi-v7a|x86) set -- "$abi" ;;
            x86_64) set -- x86_64 x86 ;;
            *) set -- ;;
        esac
        for a in "$@"; do
            u="$(printf '%s\n' "$SMARTTUBE_URLS" | grep "_$a\.apk\$" | head -n 1)"
            [ -z "$u" ] || break
        done
    fi
    printf '%s\n' "$u"
}

do_smarttube() {
    local have beta url file result now p old=''
    step "SmartTube on $DEV_LABEL"
    have="$(version_of "$SMARTTUBE_PKG")"
    beta="$(version_of org.smarttube.beta)"
    if [ -z "$have" ] && [ -n "$beta" ]; then ok "SmartTube (beta, $beta) is already on this box, so it was left as it is"; return; fi
    smarttube_release
    if [ -z "$SMARTTUBE_URLS" ]; then note "Could not reach SmartTube's releases on GitHub, so it was skipped. Run this again later."; return; fi
    if [ -n "$have" ] && [ "$(printf '%s' "$have" | tr -cd '0-9.')" = "$SMARTTUBE_VER" ]; then
        ok "SmartTube is already the newest ($have)"; return
    fi
    url="$(smarttube_url_for_box)"
    if [ -z "$url" ]; then note "SmartTube's newest release has no file for this box's processor, so it was skipped."; return; fi
    file="$WORK/${url##*/}"
    case " $SMARTTUBE_GOT " in
        *" ${url##*/} "*) ;;
        *)  say "   Downloading SmartTube $SMARTTUBE_VER from its own GitHub..."
            rm -f "$file"
            if ! fetch "$url" "$file" || [ ! -s "$file" ]; then
                rm -f "$file"; note 'SmartTube could not be downloaded. Nothing was changed.'; return
            fi
            SMARTTUBE_GOT="$SMARTTUBE_GOT ${url##*/}" ;;
    esac
    result="$(install_apk "$file" SmartTube)"
    case "$result" in
        ok) now="$(version_of "$SMARTTUBE_PKG")"; [ -n "$now" ] || now="$SMARTTUBE_VER"
            if [ -n "$have" ]; then ok "SmartTube updated $have -> $now"; else ok "SmartTube installed ($now)"; fi ;;
        other-key) note 'A SmartTube from somewhere else is on this box, so it could not be updated. It was left alone.' ;;
        too-old) note "This box's Android is too old for SmartTube. Skipped." ;;
        newer) ok "SmartTube on the box ($have) is already newer than the release" ;;
        *) note 'SmartTube could not be installed (see the line above). Nothing was removed.' ;;
    esac
    # SmartTube changed its package name at the end of 2025: one from before that no longer updates itself
    for p in com.teamsmart.videomanager.tv com.liskovsoft.smarttubetv.beta app.smarttube.fdroid; do
        case "$(S "pm path $p")" in *package:*) old="$old $p" ;; esac
    done
    [ -z "$old" ] || note "An older SmartTube from before its rename is also on this box ($old ). It no longer updates: once the new one is set up, you can uninstall the old one in Settings > Apps."
}

finish_device() {
    local port out
    case "$T" in
        *:[0-9]*|*._adb-tls-connect._tcp*) ;;
        *)  note 'Connected by USB cable: debugging was left on. Switch it off in Developer options if you like.'; return ;;
    esac
    if [ $KEEP_DEBUGGING -eq 1 ]; then
        A disconnect "$T" >/dev/null
        note 'Debugging was left on (--keep-debugging). Switch it off on the device when you are done.'
        OPENED=0; AUTHED=0; return
    fi
    # The Home button may need fixing, and only another run over this connection can do it (see do_home)
    if [ "${HOME_UNSURE:-0}" = 1 ]; then
        A disconnect "$T" >/dev/null
        note 'Debugging was left on so this can be run again to fix the Home button. Once it is fixed, the next run switches debugging off.'
        OPENED=0; AUTHED=0; return
    fi
    # Still reachable? A device that dropped off the Wi-Fi or went to sleep can't be switched off from here.
    if [ "$(A -s "$T" get-state)" != device ]; then
        A disconnect "$T" >/dev/null
        OPENED=0; AUTHED=0
        note 'Lost the connection before debugging could be switched off. On the device, switch off Network / ADB / Wireless debugging in Developer options.'
        return
    fi
    # The same switches as Developer options: ADB debugging, then Wireless debugging, off. This ends the
    # connection, so the device can't be reached from the Wi-Fi until someone turns debugging on again.
    A -s "$T" shell 'settings put global adb_enabled 0; settings put global adb_wifi_enabled 0' >/dev/null
    A disconnect "$T" >/dev/null
    OPENED=0; AUTHED=0
    case "$T" in
        *._adb-tls-connect._tcp*) ok 'Debugging switched off (turn it on again next time you update)'; return ;;
    esac
    # Checked from outside: only a refused connection counts as closed.
    port="${T##*:}"
    sleep 4
    out="$(A connect "$T")"
    A disconnect "$T" >/dev/null   # nothing is left registered by the check, whatever it found
    case "$out" in
        *'onnection refused'*|*'actively refused'*)
            ok 'Debugging switched off (turn it on again next time you update)' ;;
        *'connected to'*|*'failed to authenticate'*)
            note "The device still answers on port $port. On it, switch off Network debugging / ADB debugging in Developer options." ;;
        *)  note "Could not check that debugging is off ($out). On the device, check Developer options." ;;
    esac
}

update_device() {   # $1 = address or adb serial, $2 = 1 when adb could already reach it before this run
    T=''
    OPENED=0
    AUTHED=0
    DEV_LABEL="$1"
    step "Connecting to $1"
    if [ "$2" = 1 ]; then
        T="$1"
    elif ! connect_addr "$1"; then
        say "   Nothing answered at $1."
        say '   Check: it is on, on the same Wi-Fi as this device, and its debugging switch is on (see the README).'
        if ! pair_then_connect; then release_conn; note "Skipped: could not reach $1."; return; fi
    fi
    if ! wait_for_allow; then
        release_conn
        note 'Skipped: it did not allow this computer within two minutes. Run this again and press Allow.'
        return
    fi
    AUTHED=1
    local maker model kind features props try pk
    RECORD_BUSY=0
    HOME_UNSURE=0
    # What the device is, in one command with an end marker (asked twice at most): a reply cut off by a dropped
    # connection must never turn a SHIELD into "some Android TV box", or a TV box into a phone.
    for try in 1 2; do
        [ $try -eq 1 ] || sleep 3
        props="$(S 'getprop ro.product.manufacturer; getprop ro.product.model; getprop ro.build.version.release; getprop ro.build.version.sdk; echo gp-end' \
            | tr -d '\r' | grep -v '^WARNING: *linker')"
        [ "$(printf '%s\n' "$props" | sed -n '5p')" = gp-end ] && break
        props=''
    done
    for try in 1 2; do
        [ $try -eq 1 ] || sleep 3
        # A real answer ran to its end marker and lists features (every Android device has some)
        features="$(S 'pm list features 2>/dev/null; echo pm-rc:$?' | tr -d '\r')"
        case "$(printf '%s\n' "$features" | grep -v '^$' | tail -n 1)" in
            pm-rc:*) printf '%s\n' "$features" | grep -q '^feature:' && break ;;
        esac
        features=''
    done
    maker="$(printf '%s\n' "$props" | sed -n '1p')"
    model="$(printf '%s\n' "$props" | sed -n '2p')"
    RELEASE="$(printf '%s\n' "$props" | sed -n '3p')"
    SDK="$(printf '%s\n' "$props" | sed -n '4p' | tr -cd '0-9')"; [ -n "$SDK" ] || SDK=0
    # The box answered in full (gp-end) but some boxes leave a name blank: that is not a dropped reply
    if [ -n "$props" ]; then
        [ -n "$maker" ] || maker='Unknown maker'
        [ -n "$model" ] || model='box'
    fi
    if [ -z "$props" ] || [ -z "$features" ]; then
        DEV_LABEL="$T"
        note "Could not read what this device is (the connection dropped?), so nothing was changed. Run this again."
        step "Finishing $T"
        finish_device
        return
    fi
    # Fire TV, not a Fire tablet: Amazon's TV models are called AFT..., and every Fire TV declares
    # amazon.hardware.fire_tv, including Fire TV Edition TVs made by Toshiba, Insignia and others
    IS_FIRE=0
    case "$model" in AFT*) IS_FIRE=1 ;; esac
    case "$features" in *amazon.hardware.fire_tv*) IS_FIRE=1 ;; esac
    case "$features" in
        *android.software.leanback*|*android.hardware.type.television*|*amazon.hardware.fire_tv*) kind=tv ;;
        *feature:*) if [ $IS_FIRE -eq 1 ]; then kind=tv; else kind=phone; fi ;;
        *) kind=tv ;;   # the feature list could not be read: treated as a box, as the Windows script does
    esac
    # Some cheap TV boxes don't say they are TVs. One that already has the clean home screen is a box; one that
    # only has StreamFlix for TV is asked about (a phone may have had the TV app put on it by mistake).
    if [ "$kind" = phone ]; then
        # From the box's full app list (with its end marker), so a dropped reply can't make a box a phone
        pk="$(pm_list '')"
        if ! installed_answered "$pk"; then
            note "Could not read what this device is (the connection dropped?), so nothing was changed. Run this again."
            step "Finishing $T"
            finish_device
            return
        fi
        if printf '%s\n' "$pk" | grep -qx "package:$LAUNCHER_PKG"; then kind=tv
        elif printf '%s\n' "$pk" | grep -qx "package:$TV_PKG"; then
            case "$(ask "$maker $model has StreamFlix for TV but doesn't say it is a TV. Is it a TV box (it gets the clean home screen)? [y/N]")" in
                [yY]*) kind=tv ;;
            esac
        fi
    fi
    DEV_LABEL="$maker $model"
    DEV_MAKER="$maker"
    BOX_TYPE=''
    [ "$kind" != tv ] || BOX_TYPE="$(read_box_type)"
    LAUNCHER_HERE=0
    HOME_BEFORE=''
    if [ "$kind" = tv ]; then ok "Connected: $maker $model (TV), Android $RELEASE"
    else ok "Connected: $maker $model (phone or tablet), Android $RELEASE"; fi
    [ $NO_WAKE -eq 1 ] || S 'input keyevent KEYCODE_WAKEUP' >/dev/null

    if [ $UNDO -eq 1 ]; then
        do_undo
    else
        [ $SKIP_STREAMFLIX -eq 1 ] || do_streamflix "$kind"
        if [ "$kind" = tv ]; then
            # In this order: apps first; the box's ads and bloat off; then Home, so the box's own home screen
            # is only ever switched off once the clean one is installed and seen running. Home is read before
            # anything is installed: the box's own home screen is only ever switched off if it was Home.
            HOME_BEFORE="$(home_now)"
            [ $SKIP_SMARTTUBE -eq 1 ] || do_smarttube
            if [ $SKIP_LAUNCHER -eq 0 ]; then
                do_launcher
            elif [ -n "$(version_of "$LAUNCHER_PKG")" ]; then
                LAUNCHER_HERE=1
            fi
            [ $SKIP_DEBLOAT -eq 1 ] || do_debloat
            if [ $LAUNCHER_HERE -eq 1 ] && [ $SKIP_LAUNCHER -eq 0 ]; then do_home; fi
        fi
    fi
    step "Finishing $DEV_LABEL"
    finish_device
}

# ---------------------------------------------------------------- start
say ''
say "${C_B}StreamFlix box update${C_0}"
if [ $UNDO -eq 1 ]; then
    say "Switches back on everything this kit switched off. Apps it installed stay."
else
    say 'Updates StreamFlix, SmartTube and the clean home screen, and switches off the box'"'"'s ads and bloat.'
    say 'Nothing is deleted; --undo switches it all back on.'
fi

step 'Getting ready'
find_adb
version_out="$(A version)"
case "$version_out" in
    *'Android Debug Bridge'*) ;;
    *)  # A downloaded copy that can't run here is removed, so the next run can fetch or find a working one
        [ "$ADB" = "$WORK/platform-tools/adb" ] && rm -rf "$WORK/platform-tools"
        case "$version_out" in
            *[Bb]'ad CPU type'*) stop_all "This adb ($ADB) is for Intel Macs. Remove it, or run: softwareupdate --install-rosetta --agree-to-license, then run this again." ;;
            *) stop_all "adb would not start: $version_out. Run this again; it fetches a fresh copy." ;;
        esac ;;
esac
A start-server >/dev/null
ok 'adb is ready'

# Devices adb can already reach (a USB cable, or connected earlier) are offered too.
SEEN=()
while IFS= read -r line; do [ -n "$line" ] && SEEN+=("$line"); done <<EOF
$("$ADB" devices </dev/null 2>/dev/null | tr -d '\r' | awk 'NR > 1 && ($2 == "device" || $2 == "unauthorized") { print $1 }')
EOF

TARGETS=()
PRESENT=()
# add_target ADDRESS: 192.168.1.50 and 192.168.1.50:5555 are the same device, so it is updated once
add_target() {
    local n="$1" s
    [ -n "$n" ] || return
    case "$n" in *:[0-9]*|*._tcp*) ;; *.*) n="$n:5555" ;; esac
    for s in "${TARGETS[@]+"${TARGETS[@]}"}"; do [ "$s" = "$n" ] && return; done
    TARGETS+=("$n"); PRESENT+=(0)
}
if [ ${#BOXES[@]} -gt 0 ]; then
    for b in "${BOXES[@]}"; do add_target "$b"; done
else
    step 'Which devices'
    if [ ${#SEEN[@]} -gt 0 ]; then
        say '   Already connected:'
        for s in "${SEEN[@]}"; do say "     $s"; done
        case "$(ask 'Update these too? [Y/n]')" in
            [nN]*) ;;
            *) for s in "${SEEN[@]}"; do TARGETS+=("$s"); PRESENT+=(1); done ;;
        esac
    fi
    say '   The address is in the device'"'"'s Settings, under Network or About (it looks like 192.168.1.50).'
    typed="$(ask 'Type the address of each device to update, separated by spaces (Enter when done):')"
    for b in $typed; do add_target "$b"; done
fi
[ ${#TARGETS[@]} -gt 0 ] || stop_all 'No device to update.'

idx=0
while [ $idx -lt ${#TARGETS[@]} ]; do
    update_device "${TARGETS[$idx]}" "${PRESENT[$idx]}"
    idx=$((idx + 1))
done

show_summary
