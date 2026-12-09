#!/usr/bin/env bash
# StreamFlix box update, for a Mac, an Android phone (in Termux) or a Linux PC.
#
# Over the home Wi-Fi (or a USB cable), on every Android device you point it at, it installs or updates:
#   - StreamFlix, always the newest release from github.com/ByteSizeData/streamflix:
#     the TV app on a TV box, the phone app on a phone or tablet;
#   - the clean home screen on a TV box, the newest launcher.apk from github.com/ByteSizeData/streamflix-box.
# It removes nothing, turns nothing off and leaves every other app as it is.
# Update-Box.ps1 next to this file does the same from a Windows PC.
#
# Run it with the one line in the README, or:  bash update-box.sh [options]
# Options:
#   --box ADDRESS        a device's address, like 192.168.1.50 or 192.168.1.50:5555 (repeat for several)
#   --keep-debugging     leave each device's debugging switch on afterwards
#   --skip-streamflix    --skip-launcher    --no-home    leave that part out
#   --no-wake            don't wake the TV at the start
#   --launcher-apk FILE  install this launcher.apk instead of downloading the published one
#   --adb PATH           use this adb instead of finding or downloading one
#   --yes                don't ask before installing StreamFlix on a phone that doesn't have it

STREAMFLIX_REPO='ByteSizeData/streamflix'
KIT_REPO='ByteSizeData/streamflix-box'
TV_PKG='app.streamflix.tv'
TV_APK_NAME='streamflix-tv.apk'
PHONE_PKG='app.streamflix.mobile'
PHONE_APK_NAME='streamflix-mobile.apk'
LAUNCHER_PKG='com.gathin.tvhome'
LAUNCHER_HOME='com.gathin.tvhome/.MainActivity'
UA='StreamFlix-box-update'

BOXES=()
KEEP_DEBUGGING=0
SKIP_STREAMFLIX=0
SKIP_LAUNCHER=0
NO_HOME=0
NO_WAKE=0
ASSUME_YES=0
LAUNCHER_APK=''
ADB="${ADB:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --box) BOXES+=("${2:-}"); shift ;;
        --keep-debugging) KEEP_DEBUGGING=1 ;;
        --skip-streamflix) SKIP_STREAMFLIX=1 ;;
        --skip-launcher) SKIP_LAUNCHER=1 ;;
        --no-home) NO_HOME=1 ;;
        --no-wake) NO_WAKE=1 ;;
        --yes) ASSUME_YES=1 ;;
        --launcher-apk) LAUNCHER_APK="${2:-}"; shift ;;
        --adb) ADB="${2:-}"; shift ;;
        -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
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
    curl -fL --retry 3 --connect-timeout 20 -sS -A "$UA" -o "$2.part" "$1" && mv -f "$2.part" "$2"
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
    LATEST="$(curl -fsS --connect-timeout 20 -A "$UA" "https://api.github.com/repos/$STREAMFLIX_REPO/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -n 1)"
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
    local home_before had_it a11y_before a11y_on result i start running set_out home_after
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
    home_before="$(home_now)"
    had_it="$(version_of "$LAUNCHER_PKG")"
    # The remote-button helpers that are on now. Android drops the home screen's own helper from this list when
    # the app is updated (sometimes late), so it is read before the update and put back afterwards.
    a11y_before="$(S 'settings get secure enabled_accessibility_services')"
    a11y_on="$(S 'settings get secure accessibility_enabled')"
    case "$a11y_on" in 0|1) ;; *) a11y_on=1 ;; esac
    result="$(install_apk "$LAUNCHER_READY" 'Home screen')"
    case "$result" in
        ok) ;;
        other-key) note 'A clean home screen built on a different computer is on this box, so it could not be updated. It was left alone: replacing it means uninstalling it, which loses its data.'; return ;;
        newer) ok 'The home screen on the box is already newer than this kit'; return ;;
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
    # Started as a plain app first: a home screen that does not start, or does not stay running, is never made Home.
    start="$(S "am start -n $LAUNCHER_HOME")"
    running=''
    case "$start" in
        *Error*) ;;
        *)  i=0
            while [ $i -lt 10 ] && [ -z "$running" ]; do sleep 1; running="$(S "pidof $LAUNCHER_PKG" | tr -d '[:space:]')"; i=$((i + 1)); done
            if [ -n "$running" ]; then sleep 3; running="$(S "pidof $LAUNCHER_PKG" | tr -d '[:space:]')"; fi ;;
    esac
    if [ -z "$running" ]; then
        note "The clean home screen was installed but did not start, so Home was left as it was. ($start)"; return
    fi
    S "pm grant $LAUNCHER_PKG android.permission.ACCESS_FINE_LOCATION 2>/dev/null; cmd package compile -m speed -f $LAUNCHER_PKG" >/dev/null
    if [ -n "$had_it" ]; then ok 'Clean home screen updated'; else ok 'Clean home screen installed'; fi
    if [ $IS_FIRE -eq 1 ]; then
        note "Fire TV keeps Amazon's home screen for the Home button. The clean home screen is in Your Apps & Channels."
        S 'input keyevent KEYCODE_HOME' >/dev/null
    elif [ $NO_HOME -eq 1 ]; then
        note 'Home button left as it was (--no-home).'
    else
        set_out="$(S "cmd package set-home-activity --user 0 $LAUNCHER_HOME")"
        home_after="$(home_now)"
        case "$home_after" in
            "$LAUNCHER_PKG"/*) ok 'The Home button opens the clean home screen' ;;
            *)  case "$home_after/$set_out" in
                    android/*Success*)
                        note 'Pressing Home may ask which home screen to use the first time: pick the clean one, then "Always".' ;;
                    *)  # Put the box's own Home back, as it was before (only a plain component name is used)
                        case "$home_before" in
                            "$LAUNCHER_PKG"/*|*[!A-Za-z0-9._/\$]*) ;;
                            [A-Za-z]*/?*) S "cmd package set-home-activity --user 0 '$home_before'" >/dev/null ;;
                        esac
                        note "This box keeps its own home screen for the Home button. The clean one is installed and opens from the Apps row." ;;
                esac ;;
        esac
        S 'input keyevent KEYCODE_HOME' >/dev/null
    fi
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
    local maker model kind features
    maker="$(S 'getprop ro.product.manufacturer')"
    model="$(S 'getprop ro.product.model')"
    RELEASE="$(S 'getprop ro.build.version.release')"
    SDK="$(S 'getprop ro.build.version.sdk' | tr -cd '0-9')"; [ -n "$SDK" ] || SDK=0
    features="$(S 'pm list features')"
    # Fire TV, not a Fire tablet: Amazon's TV models are called AFT..., and declare amazon.hardware.fire_tv
    IS_FIRE=0
    case "$maker" in
        *Amazon*|*amazon*)
            case "$model$features" in AFT*|*amazon.hardware.fire_tv*) IS_FIRE=1 ;; esac ;;
    esac
    case "$features" in
        *android.software.leanback*|*android.hardware.type.television*|*amazon.hardware.fire_tv*) kind=tv ;;
        *feature:*) if [ $IS_FIRE -eq 1 ]; then kind=tv; else kind=phone; fi ;;
        *) kind=tv ;;   # the feature list could not be read: treated as a box, as the Windows script does
    esac
    # Some cheap TV boxes don't say they are TVs. One that already has the clean home screen is a box; one that
    # only has StreamFlix for TV is asked about (a phone may have had the TV app put on it by mistake).
    if [ "$kind" = phone ]; then
        if [ -n "$(version_of "$LAUNCHER_PKG")" ]; then kind=tv
        elif [ -n "$(version_of "$TV_PKG")" ]; then
            case "$(ask "$maker $model has StreamFlix for TV but doesn't say it is a TV. Is it a TV box (it gets the clean home screen)? [y/N]")" in
                [yY]*) kind=tv ;;
            esac
        fi
    fi
    DEV_LABEL="$maker $model"
    if [ "$kind" = tv ]; then ok "Connected: $maker $model (TV), Android $RELEASE"
    else ok "Connected: $maker $model (phone or tablet), Android $RELEASE"; fi
    [ $NO_WAKE -eq 1 ] || S 'input keyevent KEYCODE_WAKEUP' >/dev/null

    [ $SKIP_STREAMFLIX -eq 1 ] || do_streamflix "$kind"
    if [ "$kind" = tv ] && [ $SKIP_LAUNCHER -eq 0 ]; then do_launcher; fi
    step "Finishing $DEV_LABEL"
    finish_device
}

# ---------------------------------------------------------------- start
say ''
say "${C_B}StreamFlix box update${C_0}"
say 'Updates StreamFlix, and the clean home screen on TV boxes. Removes nothing.'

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
