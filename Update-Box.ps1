<#
StreamFlix box update.

Installs or updates two things on an Android TV box, over the home Wi-Fi:
  - StreamFlix (always the newest release, from github.com/ByteSizeData/streamflix),
  - the clean home screen (the newest launcher.apk from github.com/ByteSizeData/streamflix-box).
It removes nothing, turns nothing off and leaves every other app as it is.

Run it from a Windows PC on the same Wi-Fi as the box, with the one line in
github.com/ByteSizeData/streamflix-box, or in PowerShell:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Update-Box.ps1
Options: -Box 192.168.1.50   the box's address, so it is not asked for
         -KeepDebugging      leave the box's debugging switch on afterwards
         -SkipStreamFlix / -SkipLauncher / -NoHome   leave that part out
         -LauncherApk <file>  install this launcher.apk instead of downloading the published one
#>
param(
    [string]$Box = '',
    [switch]$KeepDebugging,
    [switch]$SkipStreamFlix,
    [switch]$SkipLauncher,
    [switch]$NoHome,
    [string]$LauncherApk = ''
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Work = Join-Path $env:LOCALAPPDATA 'StreamFlixBoxUpdate'
New-Item -ItemType Directory -Force $Work | Out-Null

$StreamFlixPkg = 'app.streamflix.tv'
$StreamFlixApk = 'https://github.com/ByteSizeData/streamflix/releases/latest/download/streamflix-tv.apk'
$StreamFlixApi = 'https://api.github.com/repos/ByteSizeData/streamflix/releases/latest'
$LauncherPkg = 'com.gathin.tvhome'
$LauncherHome = 'com.gathin.tvhome/.MainActivity'
$LauncherUrl = 'https://github.com/ByteSizeData/streamflix-box/releases/latest/download/launcher.apk'
$PlatformTools = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'

$Summary = New-Object System.Collections.Generic.List[string]

function Say([string]$Text, [string]$Color = 'Gray') { Write-Host $Text -ForegroundColor $Color }
function Step([string]$Text) { Write-Host ''; Write-Host "== $Text" -ForegroundColor Cyan }
function Done([string]$Text) { Say "   $Text" 'Green'; $Summary.Add("OK    $Text") }
function Note([string]$Text) { Say "   $Text" 'Yellow'; $Summary.Add("NOTE  $Text") }
function Stop-Update([string]$Text) {
    Write-Host ''
    Say $Text 'Red'
    Say 'Nothing on the box was removed. You can run this again at any time.' 'Gray'
    Write-Host ''
    try { Stop-Transcript | Out-Null } catch {}
    exit 1
}

# ---------------------------------------------------------------- adb
function Find-Adb {
    foreach ($p in @((Join-Path $Here 'platform-tools\adb.exe'), (Join-Path $Work 'platform-tools\adb.exe'))) {
        if (Test-Path $p) { return $p }
    }
    $onPath = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    Say '   Getting Android platform-tools (adb) from Google, once...'
    $zip = Join-Path $Work 'platform-tools.zip'
    Invoke-WebRequest -UseBasicParsing -Uri $PlatformTools -OutFile $zip
    Expand-Archive -Path $zip -DestinationPath $Work -Force
    Remove-Item $zip -Force
    $p = Join-Path $Work 'platform-tools\adb.exe'
    if (-not (Test-Path $p)) { Stop-Update 'Could not get adb from Google. Check the PC is online and try again.' }
    return $p
}

function Quote-Arg([string]$a) {
    if ($a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    return '"' + ($a -replace '"', '\"') + '"'
}

# Runs adb and returns @{ Code; Text } with stdout and stderr together. A ProcessStartInfo keeps the
# arguments exactly as written (Windows PowerShell 5.1 drops inner double quotes from native arguments).
function Adb([string[]]$AdbArgs, [int]$TimeoutSec = 600) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:AdbExe
    $psi.Arguments = ($AdbArgs | ForEach-Object { Quote-Arg $_ }) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        return @{ Code = -1; Text = 'timed out' }
    }
    $p.WaitForExit()
    return @{ Code = $p.ExitCode; Text = ($outTask.Result + $errTask.Result).Trim() }
}

function Sh([string]$Command) { return (Adb @('-s', $script:Target, 'shell', $Command) 120).Text.Trim() }

function Test-Port([string]$HostName, [int]$Port) {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect($HostName, $Port, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne(2000)
        if ($ok) { try { $c.EndConnect($ar) } catch { $ok = $false } }
        $c.Close()
        return $ok
    } catch { return $false }
}

# 'open', 'closed' (the box refused the connection: nothing listens there), or 'unknown' (no answer at all,
# no route: the box may be asleep or gone, so nothing can be said about the port)
function Get-PortState([string]$HostName, [int]$Port) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($HostName, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(3000)) { return 'unknown' }
        try { $c.EndConnect($ar); return 'open' } catch {
            $se = $_.Exception
            while ($se -and -not ($se -is [System.Net.Sockets.SocketException])) { $se = $se.InnerException }
            if ($se -and $se.SocketErrorCode -eq [System.Net.Sockets.SocketError]::ConnectionRefused) { return 'closed' }
            return 'unknown'
        }
    } catch { return 'unknown' } finally { $c.Close() }
}

function Connect-Box([string]$Address) {
    $t = if ($Address -match ':\d+$') { $Address } else { "${Address}:5555" }
    $r = Adb @('connect', $t) 30
    if ($r.Text -match 'connected to') { return $t }
    return $null
}

function Version-Of([string]$Pkg) {
    $line = Sh "dumpsys package $Pkg | grep -m1 versionName"
    if ($line -match 'versionName=(\S+)') { return $Matches[1] }
    return ''
}

function Home-Now {
    $r = Sh 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME | tail -n 1'
    return $r.Trim()
}

function Install-Apk([string]$Path, [string]$What) {
    $r = Adb @('-s', $script:Target, 'install', '-r', $Path) 900
    if ($r.Text -match '(?m)^Success') { return 'ok' }
    if ($r.Text -match 'INSTALL_FAILED_UPDATE_INCOMPATIBLE|signatures do not match') { return 'other-key' }
    if ($r.Text -match 'INSTALL_FAILED_OLDER_SDK') { return 'too-old' }
    if ($r.Text -match 'INSTALL_FAILED_VERSION_DOWNGRADE') { return 'newer' }
    Say "   $What install said: $($r.Text)" 'DarkGray'
    return 'failed'
}

# ---------------------------------------------------------------- start
Write-Host ''
Say 'StreamFlix box update' 'White'
Say 'Updates StreamFlix and the clean home screen. Removes nothing.' 'Gray'
try { Start-Transcript -Path (Join-Path $Work 'last-run.txt') -Force | Out-Null } catch {}

Step 'Getting ready on this PC'
$script:AdbExe = Find-Adb
[void](Adb @('start-server') 60)
Done 'adb is ready'

Step 'Finding the box'
if (-not $Box) {
    Say '   On the box, the address is in Settings, under Network / About (it looks like 192.168.1.50).'
    $Box = (Read-Host '   Type the box''s address').Trim()
}
if (-not $Box) { Stop-Update 'No address typed.' }
$script:Target = Connect-Box $Box
if (-not $script:Target) {
    Say "   The box did not answer at $Box." 'Yellow'
    Say '   Check: the box is on, on the same Wi-Fi as this PC, and its debugging switch is on (github.com/ByteSizeData/streamflix-box says where).'
    Say '   Boxes with "Wireless debugging" (Chromecast with Google TV, Google TV Streamer) need a pairing code:'
    Say '   on the box open Developer options > Wireless debugging > Pair device with pairing code.'
    $pairAt = (Read-Host '   The address shown under the pairing code (like 192.168.1.50:37123), or Enter to stop').Trim()
    if (-not $pairAt) { Stop-Update 'Stopped: the box could not be reached.' }
    $code = (Read-Host '   The 6-digit pairing code').Trim()
    $pr = Adb @('pair', $pairAt, $code) 60
    if ($pr.Text -notmatch 'Successfully paired') { Stop-Update "Pairing did not work: $($pr.Text)" }
    $conn = (Read-Host '   Now the address on the Wireless debugging screen itself, under "IP address & Port"').Trim()
    $script:Target = Connect-Box $conn
    if (-not $script:Target) { Stop-Update "The box did not answer at $conn." }
}

$ready = $false
for ($i = 0; $i -lt 60; $i++) {
    $s = (Adb @('-s', $script:Target, 'get-state') 15).Text
    if ($s -match '(?m)^device\s*$') { $ready = $true; break }
    if ($i -eq 0 -or $s -match 'offline') {
        if ($i -eq 0) { Say '   On the TV, press Allow (tick "Always allow from this computer").' 'White' }
        if ($s -match 'offline') { [void](Adb @('disconnect', $script:Target) 15); [void](Connect-Box $script:Target) }
    }
    Start-Sleep -Seconds 2
}
if (-not $ready) { Stop-Update 'The box did not allow this PC within two minutes. Run this again and press Allow on the TV.' }

$maker = Sh 'getprop ro.product.manufacturer'
$model = Sh 'getprop ro.product.model'
$release = Sh 'getprop ro.build.version.release'
$sdk = 0; [void][int]::TryParse((Sh 'getprop ro.build.version.sdk'), [ref]$sdk)
$isFire = $maker -match 'Amazon'
Done "Connected: $maker $model, Android $release"
# Wake the box (and with it the TV), so what follows is on screen.
[void](Sh 'input keyevent KEYCODE_WAKEUP')

# ---------------------------------------------------------------- StreamFlix
if (-not $SkipStreamFlix) {
    Step 'StreamFlix'
    $have = Version-Of $StreamFlixPkg
    $latest = ''
    try {
        $rel = Invoke-RestMethod -UseBasicParsing -Uri $StreamFlixApi -Headers @{ 'User-Agent' = 'StreamFlix-box-update' }
        $latest = ($rel.tag_name -replace '^v', '')
    } catch { Say '   Could not ask GitHub for the newest version; installing the newest file anyway.' 'DarkGray' }
    if ($sdk -gt 0 -and $sdk -lt 24) {
        Note "StreamFlix needs Android 7 or newer; this box has Android $release. Skipped."
    } elseif ($have -and $latest -and $have -eq $latest) {
        Done "StreamFlix is already the newest ($have)"
    } else {
        Say "   Downloading StreamFlix $latest..."
        $apk = Join-Path $Work 'streamflix-tv.apk'
        Invoke-WebRequest -UseBasicParsing -Uri $StreamFlixApk -OutFile $apk
        Say '   Installing (StreamFlix closes for a moment; saved shows and settings stay)...'
        switch (Install-Apk $apk 'StreamFlix') {
            'ok'        { $now = Version-Of $StreamFlixPkg; if ($have) { Done "StreamFlix updated $have -> $now" } else { Done "StreamFlix installed ($now)" } }
            'other-key' { Note 'A StreamFlix from a different build is on this box, so it could not be updated. It was left alone: replacing it means uninstalling it, which loses its data.' }
            'too-old'   { Note "This box's Android is too old for StreamFlix. Skipped." }
            'newer'     { Done "StreamFlix on the box ($have) is already newer than the release" }
            default     { Note 'StreamFlix could not be installed (see the line above). Nothing was removed.' }
        }
        Remove-Item $apk -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------- launcher
if (-not $SkipLauncher) {
    Step 'Clean home screen'
    if (-not $LauncherApk) {
        $LauncherApk = Join-Path $Work 'launcher.apk'
        try {
            Say '   Downloading the clean home screen...'
            Invoke-WebRequest -UseBasicParsing -Uri $LauncherUrl -OutFile $LauncherApk
        } catch {
            Remove-Item $LauncherApk -Force -ErrorAction SilentlyContinue
            Say "   $($_.Exception.Message)" 'DarkGray'
        }
    }
    if (-not (Test-Path $LauncherApk)) {
        Note "The clean home screen ($LauncherApk) could not be found or downloaded, so it was skipped."
    } elseif ($sdk -gt 0 -and $sdk -lt 26) {
        Note "The clean home screen needs Android 8 or newer; this box has Android $release. Skipped."
    } else {
        $homeBefore = Home-Now
        $hadIt = Version-Of $LauncherPkg
        # The remote-button helpers that are on now. Android drops the home screen's own helper from this list
        # when the app is updated (sometimes before a list read afterwards would see it), so it is read first.
        $a11yBefore = Sh 'settings get secure enabled_accessibility_services'
        $a11yOn = Sh 'settings get secure accessibility_enabled'
        if ($a11yOn -notmatch '^[01]$') { $a11yOn = '1' }
        $result = Install-Apk $LauncherApk 'Home screen'
        if ($result -eq 'ok') {
            # Stop the copy Android restarted mid-update (the clean-up project's installer does the same), then
            # put back a helper of the home screen's that the update or the stop took off the list: cleared and
            # written again, so Android starts the helpers anew. Checked twice, as Android removes it late.
            Start-Sleep -Seconds 2
            [void](Sh "am force-stop $LauncherPkg")
            if ($a11yBefore -like "*$LauncherPkg/*" -and $a11yBefore -notmatch "'") {
                for ($i = 0; $i -lt 2; $i++) {
                    Start-Sleep -Seconds 2
                    if ((Sh 'settings get secure enabled_accessibility_services') -ne $a11yBefore) {
                        [void](Sh "settings put secure enabled_accessibility_services ''; settings put secure enabled_accessibility_services '$a11yBefore'; settings put secure accessibility_enabled $a11yOn")
                    }
                }
                if ((Sh 'settings get secure enabled_accessibility_services') -eq $a11yBefore) { Done 'Remote-button helpers kept on' }
                else { Note 'A remote-button helper of the home screen is off now: switch it on in Settings > Accessibility.' }
            }
            # Started as a plain app first (not as Home, see the clean-up project's installer, #1274): a launcher
            # that does not start, or does not stay running, is never made Home. No -W: with the screen off it
            # waits for a first frame that never comes.
            $start = Sh "am start -n $LauncherHome"
            $running = ''
            if ($start -notmatch '(?m)^Error') {
                for ($i = 0; $i -lt 10 -and -not $running; $i++) { Start-Sleep -Seconds 1; $running = Sh "pidof $LauncherPkg" }
                if ($running) { Start-Sleep -Seconds 3; $running = Sh "pidof $LauncherPkg" }
            }
            if (-not $running) {
                Note "The clean home screen was installed but did not start, so Home was left as it was. ($start)"
            } else {
                [void](Sh "pm grant $LauncherPkg android.permission.ACCESS_FINE_LOCATION 2>/dev/null; cmd package compile -m speed -f $LauncherPkg")
                if ($hadIt) { Done 'Clean home screen updated' } else { Done 'Clean home screen installed' }
                if ($isFire) {
                    Note 'Fire TV keeps Amazon''s home screen for the Home button. The clean home screen is in Your Apps & Channels.'
                    [void](Sh 'input keyevent KEYCODE_HOME')
                } elseif ($NoHome) {
                    Note 'Home button left as it was (-NoHome).'
                } else {
                    $setOut = Sh "cmd package set-home-activity --user 0 $LauncherHome"
                    $homeNow = Home-Now
                    if ($homeNow -like "$LauncherPkg/*") {
                        Done 'The Home button opens the clean home screen'
                        [void](Sh 'input keyevent KEYCODE_HOME')
                    } elseif ($setOut -match 'Success' -and $homeNow -eq 'android') {
                        Note 'Pressing Home may ask which home screen to use the first time: pick the clean one, then "Always".'
                        [void](Sh 'input keyevent KEYCODE_HOME')
                    } else {
                        if ($homeBefore -match '^[\w.]+/[\w.$]+$' -and $homeBefore -notlike "$LauncherPkg/*") {
                            [void](Sh "cmd package set-home-activity --user 0 $homeBefore")
                        }
                        Note "This box keeps its own home screen for the Home button ($homeNow). The clean one is installed and opens from the Apps row."
                        [void](Sh 'input keyevent KEYCODE_HOME')
                    }
                }
            }
        } elseif ($result -eq 'other-key') {
            Note 'A clean home screen built on a different computer is on this box, so it could not be updated. It was left alone: replacing it means uninstalling it, which loses its data.'
        } elseif ($result -eq 'newer') {
            Done 'The home screen on the box is already newer than this kit'
        } elseif ($result -eq 'too-old') {
            Note "The clean home screen needs Android 8 or newer; this box has Android $release. Skipped."
        } else {
            Note 'The clean home screen could not be installed (see the line above). Nothing was removed.'
        }
    }
}

# ---------------------------------------------------------------- close up
Step 'Finishing'
$hostOnly = ($script:Target -split ':')[0]
$port = [int](($script:Target -split ':')[-1])
if ($KeepDebugging) {
    [void](Adb @('disconnect', $script:Target) 15)
    Note 'Debugging was left on (-KeepDebugging). Switch it off on the box when you are done.'
} elseif (((Adb @('-s', $script:Target, 'get-state') 15).Text.Trim()) -ne 'device') {
    # A box that dropped off the Wi-Fi or went to standby during the run can't be switched off from here
    [void](Adb @('disconnect', $script:Target) 15)
    Note 'Lost the connection to the box before debugging could be switched off. On the box, switch off Network / ADB / Wireless debugging in Developer options.'
} else {
    # The same switches as Developer options: ADB debugging, then Wireless debugging, off (in this order: a
    # Wireless-debugging connection ends as soon as that one is off). This ends the connection, so the box is
    # not reachable from the Wi-Fi until someone turns debugging on again.
    [void](Adb @('-s', $script:Target, 'shell', 'settings put global adb_enabled 0; settings put global adb_wifi_enabled 0') 20)
    [void](Adb @('disconnect', $script:Target) 15)
    Start-Sleep -Seconds 4
    # Checked from outside: only a refused connection counts as closed. A timeout or "no route" means it
    # could not be checked (the box may simply have gone to standby).
    $state = Get-PortState $hostOnly $port
    if ($state -eq 'closed') {
        Done 'Debugging switched off on the box (turn it on again next time you update)'
    } elseif ($state -eq 'open') {
        Note "The box still answers on port $port. On the box, switch off Network debugging / ADB debugging in Developer options."
    } else {
        Note "Could not check that debugging is off (the box did not answer at all). On the box, check Developer options."
    }
}

Write-Host ''
Say 'Summary' 'White'
$Summary | ForEach-Object { Say "  $_" }
Write-Host ''
try { Stop-Transcript | Out-Null } catch {}
