<#
StreamFlix box update.

Sets up an Android TV box over the home Wi-Fi:
  - StreamFlix (always the newest release, from github.com/ByteSizeData/streamflix),
  - SmartTube (the newest stable release, from github.com/yuliskov/SmartTube),
  - the clean home screen (the newest launcher.apk from github.com/ByteSizeData/streamflix-box),
  - turns off the box's ads and tracking with the list for its kind (debloat-<kind>.txt in the same release),
  - and hands the Home button to the clean home screen where that is safe.
Nothing is uninstalled or deleted. What it turns off is written into a file on the box itself
(/data/local/tmp/streamflix-box-disabled.txt), and -Undo turns exactly those back on, from any computer.

Run it from a Windows PC on the same Wi-Fi as the box, with the one line in
github.com/ByteSizeData/streamflix-box, or in PowerShell:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Update-Box.ps1
Options: -Box 192.168.1.50   the box's address, so it is not asked for
         -KeepDebugging      leave the box's debugging switch on afterwards
         -Undo               only turn back on what this kit turned off on the box (installs nothing)
         -SkipStreamFlix / -SkipSmartTube / -SkipLauncher / -NoDebloat / -NoHome   leave that part out
         -LauncherApk <file>  install this launcher.apk instead of downloading the published one
         -DebloatList <file>  use this list instead of downloading the published one for the box's kind
         -CheckLists <folder> only check the debloat-*.txt lists in a folder (no box needed), then stop
#>
param(
    [string]$Box = '',
    [switch]$KeepDebugging,
    [switch]$Undo,
    [switch]$SkipStreamFlix,
    [switch]$SkipSmartTube,
    [switch]$SkipLauncher,
    [switch]$NoDebloat,
    [switch]$NoHome,
    [string]$LauncherApk = '',
    [string]$DebloatList = '',
    [string]$CheckLists = ''
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Work = Join-Path $env:LOCALAPPDATA 'StreamFlixBoxUpdate'
New-Item -ItemType Directory -Force $Work | Out-Null

$StreamFlixPkg = 'app.streamflix.tv'
$StreamFlixApk = 'https://github.com/ByteSizeData/streamflix/releases/latest/download/streamflix-tv.apk'
$LauncherPkg = 'com.gathin.tvhome'
$LauncherHome = 'com.gathin.tvhome/.MainActivity'
$LauncherUrl = 'https://github.com/ByteSizeData/streamflix-box/releases/latest/download/launcher.apk'
$PlatformTools = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'
$SmartTubePkg = 'org.smarttube.stable'
$KitRelease = 'https://github.com/ByteSizeData/streamflix-box/releases/latest/download'
$StockLauncher = 'com.google.android.tvlauncher'
# What the kit turned off, kept on the box itself so the undo works from any computer or phone
$Record = '/data/local/tmp/streamflix-box-disabled.txt'

# Never turned off, whatever a list says. CORE_RE and CORE_OK are CleanYourTV's (tools/recovery.py): without
# these packages Android may not boot. NEVER is what a family box needs or what the kit handles itself (the
# home screens are only ever turned off by the Home step, which checks the result and turns them back on).
$PackageRe = '^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$'
$CoreRe = '^(android|android\.ext\.(services|shared)|com\.(google\.)?android\.sdksandbox|com\.android\.location\.fused|com\.android\.systemui|com\.android\.shell|com\.android\.phone|com\.android\.settings|com\.android\.tv\.settings|com\.(google\.)?android\.(permissioncontroller|packageinstaller|ext\.services|ext\.shared|modulemetadata)|com\.google\.android\.overlay\.modules.*|com\.android\.providers\..*|com\.cltv\.mal|com\.mediatek\.(tis|tv\.service|tv\.agent))$'
$CoreOk = '^com\.android\.providers\.(calendar|contacts|userdictionary|blockednumber)$'
$Never = @(
    'com.google.android.tungsten.setupwraith', 'com.gathin.tvhome', 'app.streamflix.tv', 'app.streamflix.mobile',
    'org.smarttube.stable', 'org.smarttube.beta', 'com.android.vending', 'com.google.android.gms',
    'com.google.android.gsf', 'com.google.android.tvrecommendations', 'com.google.android.tvlauncher',
    'com.google.android.apps.tv.launcherx', 'com.amazon.tv.launcher', 'com.google.android.katniss',
    'com.google.android.speech.pumpkin', 'com.google.android.apps.mediashell', 'com.google.android.tv.remote.service',
    'com.nvidia.shield.remote.server', 'com.google.android.youtube.tv', 'com.netflix.ninja', 'com.google.android.tv',
    'com.google.android.backdrop', 'com.android.dreams.basic', 'com.google.android.leanback.ime',
    'com.google.android.inputmethod.latin', 'com.amazon.tv.ime'
)

function Get-RefusedReason([string]$Pkg) {
    if ($Pkg -cnotmatch $PackageRe) { return 'not a package name' }
    if ($Pkg -cmatch $CoreRe -and $Pkg -cnotmatch $CoreOk) { return 'Android needs it' }
    if ($Never -ccontains $Pkg) { return 'the box needs it' }
    if ($Pkg -match '(^|\.)f?ota|updat|upgrad') { return 'firmware updates stay on' }   # -match ignores case
    return ''
}

# The package names in a list: one per line, # starts a comment (whole line or after the name)
function Read-List([string]$Path) {
    $names = @()
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        $name = ($line -replace '#.*$', '').Trim()
        if ($name) { $names += $name }
    }
    return ,$names
}

if ($CheckLists) {
    # Used by make-kit.ps1 before anything is published: every list must be readable and contain nothing refused
    $bad = 0
    $lists = @(Get-ChildItem -Path $CheckLists -Filter 'debloat-*.txt')
    if (-not $lists) { Write-Host "No debloat-*.txt in $CheckLists"; exit 1 }
    foreach ($f in $lists) {
        $names = Read-List $f.FullName
        foreach ($n in $names) {
            $why = Get-RefusedReason $n
            if ($why) { Write-Host "$($f.Name): $n is refused ($why)"; $bad++ }
        }
        $dupes = @($names | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name)
        foreach ($d in $dupes) { Write-Host "$($f.Name): $d is listed twice"; $bad++ }
        Write-Host "$($f.Name): $($names.Count) packages"
    }
    if ($bad) { exit 1 }
    exit 0
}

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
    Save-Url $PlatformTools $zip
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

# A reply only counts when the box finished it. An adb shell cut off by the Wi-Fi comes back empty and without
# an error, which would read as "nothing installed" or "nothing turned off"; so each query ends with a marker,
# and a reply without it is $null ("no clear answer"). Lines other than package:... are ignored (cheap ROMs print
# linker warnings first). Always --user 0: on Android 14 pm merges every user's answer otherwise.
function Get-PackageSet([string]$Flags = '') {
    $text = Sh "pm list packages $Flags --user 0 2>&1; echo pm-rc:`$?"
    if ($text -notmatch 'pm-rc:0\s*$') { return $null }
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($m in [regex]::Matches($text, '(?m)^package:([A-Za-z_][\w.]*)\s*$')) { [void]$set.Add($m.Groups[1].Value) }
    if (-not $Flags -and $set.Count -eq 0) { return $null }   # every box has packages: an empty list is no answer
    return ,$set
}

# Android's "which home screen?" chooser: resolve-activity answers android/com.android.internal.app.ResolverActivity
# (or just "android" on some builds). It is never a Home to go back to.
function Test-Chooser([string]$H) { return ($H -eq 'android' -or $H -like 'android/*') }

# Turns one package off, one package per shell call as CleanYourTV does. It goes on the record on the box first,
# in the same command, so nothing is ever off without being on the record; it comes off the record again only
# when Android clearly shows it still on. Returns 'ok', 'unknown' (no clear answer: it stays on the record, and
# turning on an app that is on is harmless) or what Android answered.
# -StockHome is the Home step's own way past the guard, for Google's Android TV home screen and nothing else.
function Disable-Package([string]$Pkg, [switch]$StockHome) {
    if (-not ($StockHome -and $Pkg -ceq $StockLauncher) -and (Get-RefusedReason $Pkg)) { return 'refused' }
    $out = Sh "echo $Pkg >> $Record && pm disable-user --user 0 $Pkg 2>&1; echo dis-rc:`$?"
    $off = Get-PackageSet '-d'
    if ($null -eq $off) { $script:RecordBusy = $true; return 'unknown' }
    if ($off.Contains($Pkg)) { return 'ok' }
    # Off the record again only if the command clearly finished: a reply cut off while pm still runs must not
    # leave the package off and unrecorded
    if ($out -notmatch 'dis-rc:\d+\s*$') { $script:RecordBusy = $true; return 'unknown' }
    Remove-FromRecord $Pkg
    return ($out -replace '\s*dis-rc:\d+\s*$', '')
}

# The packages that are home screens on this box (every HOME candidate), or $null when Android is too old to
# say. A list never turns one of these off: only the Home step turns off Google's Android TV home screen.
# The answer must be complete: it ends with a marker, and it holds as many home screens as it says it found.
function Get-HomePackages {
    $text = Sh "cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>&1; echo qa-rc:`$?"
    if ($text -notmatch 'qa-rc:0\s*$' -or $text -notmatch '(?m)^\s*(\d+) activities found') { return $null }
    $expected = [int]$Matches[1]
    $found = [regex]::Matches($text, '(?m)^\s*([A-Za-z_][\w.]*)/[\w.$]+\s*$')
    if ($expected -lt 1 -or $found.Count -ne $expected) { return $null }
    $pk = @()
    foreach ($m in $found) { if ($pk -cnotcontains $m.Groups[1].Value) { $pk += $m.Groups[1].Value } }
    return ,$pk
}

function Get-HomeComponent([string]$Pkg) {
    $text = Sh 'cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME'
    return [regex]::Match($text, '(?m)^\s*(' + [regex]::Escape($Pkg) + '/[\w.$]+)\s*$').Groups[1].Value
}

# Takes one package off the record. The new record replaces the old one only when grep worked and it is exactly the
# old one less that package's lines; anything else (a full disk, an odd grep) keeps the record as it was.
# Once any disable in this run came back unclear, a cut-off command may still be running on the box and could
# write to the record at the same moment, so for the rest of the run nothing is taken off it (keeping an app
# that is on on the record is harmless: the undo turns on what is already on).
$script:RecordBusy = $false
function Remove-FromRecord([string]$Pkg) {
    if ($script:RecordBusy) { return }
    $r = $Record
    [void](Sh ("[ -f $r ] || exit 0; n=`$(grep -c -x -F $Pkg $r); t=`$(wc -l < $r); grep -v -x -F $Pkg $r > $r.tmp; rc=`$?; " +
        "if [ `$rc -le 1 ] && [ `$(wc -l < $r.tmp) -eq `$((t - n)) ]; then mv $r.tmp $r; else rm -f $r.tmp; fi; [ -s $r ] || rm -f $r"))
}

# The packages on the record (each once), or $null when the box gave no clear answer
function Read-Record {
    $text = Sh "cat $Record 2>/dev/null; echo rec-end"
    if ($text -notmatch 'rec-end\s*$') { return $null }
    $names = @()
    foreach ($line in ($text -split "`n")) {
        $n = $line.Trim()
        if ($n -cmatch $PackageRe -and $names -cnotcontains $n) { $names += $n }
    }
    return ,$names
}

# Turns Google's home screen back on (it comes off the record only if it really came back) and points Home at it
function Restore-StockHome {
    [void](Sh "pm enable --user 0 $StockLauncher")
    $off = Get-PackageSet '-d'
    if ($null -ne $off -and -not $off.Contains($StockLauncher)) { Remove-FromRecord $StockLauncher }
    if ((Home-Now) -notlike "$StockLauncher/*") {
        $comp = Get-HomeComponent $StockLauncher
        if ($comp) { [void](Sh "cmd package set-home-activity --user 0 $comp") }
    }
}

# Packages that answer the Home button but are not a home screen anyone uses
$NotRealHomes = @('com.android.settings', 'com.android.tv.settings', 'com.google.android.tungsten.setupwraith',
    'com.google.android.setupwizard', 'com.android.provision')

# Whether the record lists $Pkg: 'yes', 'no' or 'unknown'. A reply cut short still proves 'yes' when a complete
# line (any line but the last) names it.
function Test-RecordLists([string]$Pkg) {
    $text = Sh "cat $Record 2>/dev/null; echo rec-end"
    $lines = @($text -split "`r?`n" | ForEach-Object { $_.Trim() })
    if ($text -match 'rec-end\s*$') { if ($lines -ccontains $Pkg) { return 'yes' } else { return 'no' } }
    if ($lines.Count -gt 1 -and ($lines[0..($lines.Count - 2)] -ccontains $Pkg)) { return 'yes' }
    return 'unknown'
}

# Set when Home may not work and the box could not say for sure: debugging then stays on, so the same line can be
# run again to fix it (switching it off would leave a box nobody can reach from the PC)
$script:HomeUnsure = $false

function Confirm-StockHome([string]$What) {
    $now = Home-Now
    if ($now -like "$StockLauncher/*") {
        Note "So that the Home button still works, $What ($now)."
    } else {
        $script:HomeUnsure = $true
        Note "The box's own home screen was set up again, but the box did not confirm that Home opens it ($now)."
    }
}

# When the clean home screen does not start, the Home button may lead nowhere. The home screens the box has decide
# first: a working one of the owner's (Projectivy, a vendor launcher) is never taken over, whatever the record says.
# Only when the box cannot say does the record count: Google's comes back on if this kit turned it off. Each is
# asked twice, 3 s apart (a connection that was just reset stays offline for a moment). Whenever Home may still
# not work and the box could not say for sure, debugging stays on so the same line can fix it.
function Invoke-HomeRescue {
    $h = Home-Now
    $homeBroken = (-not $h) -or ($h -like "$LauncherPkg/*") -or (Test-Chooser $h) -or ($h -like '*/*FallbackHome')
    if (-not $homeBroken) { Note "Home was left as it was ($h)."; return }
    $homes = Get-HomePackages
    if ($null -eq $homes) { Start-Sleep -Seconds 3; $homes = Get-HomePackages }
    if ($null -ne $homes) {
        $others = @($homes | Where-Object { $_ -cne $LauncherPkg -and $_ -cnotin $NotRealHomes })
        if ($others.Count -eq 1 -and $others[0] -ceq $StockLauncher) {
            # Google's is on and the only other one: point Home at it
            $comp = Get-HomeComponent $StockLauncher
            if ($comp) { [void](Sh "cmd package set-home-activity --user 0 $comp") }
            Confirm-StockHome 'Home now opens the box''s own home screen'
        } elseif ($others) {
            Note "The clean home screen did not start. If the Home button asks which home screen to use, pick $($others -join ' or '), then ""Always""."
        } elseif ($pkgs.Contains($StockLauncher)) {
            Restore-StockHome
            Confirm-StockHome 'the box''s own home screen was turned back on; the box had no other'
        } else {
            $script:HomeUnsure = $true
            Note 'The clean home screen did not start and this box has no other home screen. Run the line again, or restart the box.'
        }
        return
    }
    if ($pkgs.Contains($StockLauncher)) {
        $listed = Test-RecordLists $StockLauncher
        if ($listed -eq 'unknown') { Start-Sleep -Seconds 3; $listed = Test-RecordLists $StockLauncher }
        if ($listed -eq 'yes') {
            Restore-StockHome
            Confirm-StockHome 'the box''s own home screen was turned back on'
            return
        }
    }
    $script:HomeUnsure = $true
    Note 'The clean home screen did not start and the box gave no clear answer about its home screens, so nothing was changed.'
}

# Downloads $Url to $OutFile. A transfer that stalls (no data for 30 s) or runs past 30 minutes is given up and
# tried once more; a half-downloaded file never ends up under the real name.
function Save-Url([string]$Url, [string]$OutFile) {
    $part = "$OutFile.part"
    for ($try = 1; $try -le 2; $try++) {
        $res = $null; $in = $null; $out = $null
        try {
            $req = [System.Net.HttpWebRequest]::Create($Url)
            $req.UserAgent = 'StreamFlix-box-update'
            $req.Timeout = 30000
            $req.ReadWriteTimeout = 30000
            $res = $req.GetResponse()
            $in = $res.GetResponseStream()
            $out = [System.IO.File]::Create($part)
            $buf = New-Object byte[] 65536
            $deadline = (Get-Date).AddMinutes(30)
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n)
                if ((Get-Date) -gt $deadline) { throw 'The download took over 30 minutes.' }
            }
            $out.Close(); $out = $null
            $got = (Get-Item $part).Length
            if ($res.ContentLength -ge 0 -and $got -ne $res.ContentLength) { throw "The download was cut short ($got of $($res.ContentLength) bytes)." }
            Move-Item -Force $part $OutFile
            return
        } catch {
            if ($try -ge 2) { throw }
            Say "   The download stopped ($($_.Exception.Message)); trying once more..." 'DarkGray'
            Start-Sleep -Seconds 3
        } finally {
            if ($out) { $out.Close() }
            if ($in) { $in.Close() }
            if ($res) { $res.Close() }
            Remove-Item $part -Force -ErrorAction SilentlyContinue
        }
    }
}

# The newest release's tag, from where github.com/<repo>/releases/latest redirects: no API call, so GitHub's
# limit of 60 API calls an hour per address does not apply
function Get-LatestTag([string]$Repo) {
    try {
        $req = [System.Net.HttpWebRequest]::Create("https://github.com/$Repo/releases/latest")
        $req.AllowAutoRedirect = $false
        $req.UserAgent = 'StreamFlix-box-update'
        $req.Timeout = 20000
        $req.ReadWriteTimeout = 20000
        $res = $req.GetResponse()
        $loc = $res.Headers['Location']
        $res.Close()
        if ($loc -match '/releases/tag/([^/?#]+)$') { return [uri]::UnescapeDataString($Matches[1]) }
    } catch {}
    return ''
}

# The newest stable SmartTube for this box: @{ Name; Version; Url }, or $null. The universal APK, or else the
# one for the box's processor. GitHub's "latest" release has at times had no files, or only per-processor
# APKs, so the API's release list is read first (newest release with stable files), and the release page
# itself, which has no hourly limit, is the fallback.
function Find-SmartTube {
    $abi = Sh 'getprop ro.product.cpu.abi'
    $want = @('universal')
    if ($abi -match '^[\w-]+$') { $want += $abi }
    if ($abi -eq 'arm64-v8a') { $want += 'armeabi-v7a' }
    $names = @(); $tag = ''
    try {
        $rels = Invoke-RestMethod -UseBasicParsing -TimeoutSec 30 -Uri 'https://api.github.com/repos/yuliskov/SmartTube/releases?per_page=30' -Headers @{ 'User-Agent' = 'StreamFlix-box-update' }
        foreach ($r in $rels) {
            $n = @($r.assets | ForEach-Object { $_.name } | Where-Object { $_ -match '^SmartTube_stable_[0-9][0-9.]*_[\w-]+\.apk$' })
            if ($n) { $names = $n; $tag = $r.tag_name; break }
        }
    } catch {}
    if (-not $names) {
        try {
            $tag = Get-LatestTag 'yuliskov/SmartTube'
            if ($tag) {
                $html = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 -Uri "https://github.com/yuliskov/SmartTube/releases/expanded_assets/$tag" -UserAgent 'StreamFlix-box-update').Content
                $names = @([regex]::Matches($html, 'SmartTube_stable_[0-9][0-9.]*_[\w-]+\.apk') | ForEach-Object { $_.Value } | Sort-Object -Unique)
            }
        } catch {}
    }
    foreach ($w in $want) {
        $pick = $names | Where-Object { $_ -match ('^SmartTube_stable_[0-9][0-9.]*_' + [regex]::Escape($w) + '\.apk$') } | Select-Object -First 1
        if ($pick) {
            return @{ Name = $pick; Version = [regex]::Match($pick, '_stable_([0-9.]+)_').Groups[1].Value
                      Url = "https://github.com/yuliskov/SmartTube/releases/download/$tag/$pick" }
        }
    }
    return $null
}

# ---------------------------------------------------------------- start
Write-Host ''
Say 'StreamFlix box update' 'White'
Say 'Updates StreamFlix, SmartTube and the clean home screen, and turns off ads and tracking. Uninstalls nothing.' 'Gray'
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

# Maker, model and Android version in one answer that must end with its marker (a dropped reply would make a
# SHIELD look like any other box and pick the wrong list)
$props = ''
for ($i = 0; $i -lt 2 -and $props -notmatch '(?m)^gp-end\s*$'; $i++) {
    if ($i) { Start-Sleep -Seconds 2 }
    $props = Sh 'echo "mk=$(getprop ro.product.manufacturer)"; echo "md=$(getprop ro.product.model)"; echo "rl=$(getprop ro.build.version.release)"; echo "sd=$(getprop ro.build.version.sdk)"; echo gp-end'
}
function Get-Prop([string]$Key) { if ($props -match "(?m)^$Key=(.*?)\s*$") { return $Matches[1] } return '' }
$maker = Get-Prop 'mk'; $model = Get-Prop 'md'; $release = Get-Prop 'rl'
$sdk = 0; [void][int]::TryParse((Get-Prop 'sd'), [ref]$sdk)
if ($props -notmatch '(?m)^gp-end\s*$') { Stop-Update 'The box stopped answering. Check it is on and on the Wi-Fi, then run this again.' }
# Some no-name boxes leave these blank: that is an answer, not a dropped reply
if (-not $maker) { $maker = 'Unknown maker' }
if (-not $model) { $model = 'box' }
# What kind of device this is decides the debloat list and whether Home may be handed over. Both answers must
# be complete (a dropped reply would make a TV box look like a phone), so each is asked twice at most.
$features = ''; $pkgs = $null
function Test-Features { return ($features -match 'pm-rc:0\s*$' -and $features -match '(?m)^feature:') }
for ($i = 0; $i -lt 2; $i++) {
    if (-not (Test-Features)) { $features = Sh "pm list features 2>&1; echo pm-rc:`$?" }
    if ($null -eq $pkgs) { $pkgs = Get-PackageSet }
    if ((Test-Features) -and $null -ne $pkgs) { break }
    Start-Sleep -Seconds 2
}
if (-not (Test-Features) -or $null -eq $pkgs) { Stop-Update 'Could not read what this device is (the box stopped answering?). Check it is on and on the Wi-Fi, then run this again.' }
$isFire = ($model -match '^AFT') -or ($features -match 'feature:amazon\.hardware\.fire_tv')
if ($isFire) { $kind = 'firetv' }
elseif ($features -notmatch 'feature:android\.software\.leanback') { $kind = 'phone' }
elseif ($maker -match 'NVIDIA') { $kind = 'shield' }
elseif ($pkgs.Contains('com.google.android.apps.tv.launcherx')) { $kind = 'googletv' }
else { $kind = 'androidtv' }
$kindName = @{ firetv = 'Fire TV'; phone = 'phone or tablet'; shield = 'SHIELD'; googletv = 'Google TV'; androidtv = 'Android TV' }[$kind]
if ($kind -eq 'phone') {
    $StreamFlixPkg = 'app.streamflix.mobile'
    $StreamFlixApk = 'https://github.com/ByteSizeData/streamflix/releases/latest/download/streamflix-mobile.apk'
}
Done "Connected: $maker $model, Android $release ($kindName)"
# Where Home goes now, read before anything is installed (a new home screen can turn the answer into "android")
$homeBefore = if ($Undo) { '' } else { Home-Now }
# Wake the box (and with it the TV), so what follows is on screen.
[void](Sh 'input keyevent KEYCODE_WAKEUP')

# ---------------------------------------------------------------- StreamFlix
if (-not $Undo -and -not $SkipStreamFlix) {
    Step 'StreamFlix'
    $have = Version-Of $StreamFlixPkg
    $latest = (Get-LatestTag 'ByteSizeData/streamflix') -replace '^v', ''
    if (-not $latest) { Say '   Could not ask GitHub for the newest version; installing the newest file anyway.' 'DarkGray' }
    if ($sdk -gt 0 -and $sdk -lt 24) {
        Note "StreamFlix needs Android 7 or newer; this box has Android $release. Skipped."
    } elseif ($have -and $latest -and $have -eq $latest) {
        Done "StreamFlix is already the newest ($have)"
    } else {
        Say "   Downloading StreamFlix $latest..."
        $apk = Join-Path $Work 'streamflix-tv.apk'
        try { Save-Url $StreamFlixApk $apk } catch { Remove-Item $apk -Force -ErrorAction SilentlyContinue; Say "   $($_.Exception.Message)" 'DarkGray' }
        if (-not (Test-Path $apk)) {
            Note 'StreamFlix could not be downloaded, so it was skipped this time. Run the line again later.'
        } else {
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
}

# ---------------------------------------------------------------- undo
if ($Undo) {
    Step 'Turning back on what this kit turned off'
    $names = Read-Record
    if ($null -eq $names) {
        Note 'The box gave no clear answer, so nothing was changed. Run -Undo again.'
    } elseif (-not $names) {
        Done 'This kit has not turned anything off on this box, so there is nothing to turn back on'
    } else {
        $todo = @($names | Where-Object { $pkgs.Contains($_) })
        foreach ($p in $todo) { [void](Sh "pm enable --user 0 $p") }
        $off = Get-PackageSet '-d'
        if ($null -eq $off) {
            Note 'The box gave no clear answer after turning things back on, so its record was kept. Run -Undo again to finish.'
        } else {
            $back = @($todo | Where-Object { -not $off.Contains($_) })
            $failed = @($todo | Where-Object { $off.Contains($_) })
            if ($back) { Done "Turned back on: $($back -join ', ')" }
            if ($names.Count -gt $todo.Count) { Say "   $($names.Count - $todo.Count) of them are no longer on the box." 'DarkGray' }
            if ($failed) {
                [void](Sh ("printf '%s\n' " + ($failed -join ' ') + " > $Record"))
                Note "Android did not turn these back on: $($failed -join ', '). Run -Undo again, or turn them on in Settings > Apps."
            } else {
                [void](Sh "rm -f $Record")
            }
            if ($back -ccontains $StockLauncher) {
                # Android normally goes back to Google's home screen by itself; if not, point Home at it
                if ((Home-Now) -notlike "$StockLauncher/*") {
                    $comp = Get-HomeComponent $StockLauncher
                    if ($comp) { [void](Sh "cmd package set-home-activity --user 0 $comp") }
                }
                $h = Home-Now
                if ($h -like "$StockLauncher/*") { Done "The Home button opens the box's own home screen again ($h)" }
                else { Note "The box's own home screen is back on, but Home goes to $h. Press Home and pick it, then ""Always""." }
            }
        }
    }
}

# ---------------------------------------------------------------- SmartTube
if (-not $Undo -and -not $SkipSmartTube -and $kind -ne 'phone') {
    Step 'SmartTube'
    $have = Version-Of $SmartTubePkg
    $beta = Version-Of 'org.smarttube.beta'
    $older = @('com.teamsmart.videomanager.tv', 'com.liskovsoft.smarttubetv.beta', 'app.smarttube.fdroid') | Where-Object { $pkgs.Contains($_) }
    if ($older) { Note "An older SmartTube ($($older -join ', ')) is also on this box. It was left alone." }
    if ($beta -and -not $have) {
        Done "SmartTube (beta $beta) is already on this box, so a second copy was not added"
    } else {
        $st = Find-SmartTube
        if (-not $st) {
            Note 'Could not find the newest SmartTube on GitHub, so it was skipped this time.'
        } elseif ($have -and ($have -replace '[^0-9.]', '') -eq $st.Version) {
            Done "SmartTube is already the newest ($have)"
        } else {
            Say "   Downloading SmartTube $($st.Version)..."
            $apk = Join-Path $Work 'smarttube.apk'
            try { Save-Url $st.Url $apk } catch { Remove-Item $apk -Force -ErrorAction SilentlyContinue }
            if (-not (Test-Path $apk)) {
                Note 'SmartTube could not be downloaded, so it was skipped this time.'
            } else {
                switch (Install-Apk $apk 'SmartTube') {
                    'ok'        { $now = Version-Of $SmartTubePkg; if ($have) { Done "SmartTube updated $have -> $now" } else { Done "SmartTube installed ($now)" } }
                    'other-key' { Note 'A SmartTube from a different build is on this box, so it could not be updated. It was left alone: replacing it means uninstalling it, which loses its settings.' }
                    'too-old'   { Note "This box's Android is too old for SmartTube. Skipped." }
                    'newer'     { Done "SmartTube on the box ($have) is already newer than the release" }
                    default     { Note 'SmartTube could not be installed (see the line above). Nothing was removed.' }
                }
                Remove-Item $apk -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

# ---------------------------------------------------------------- launcher
$launcherReady = $false
if (-not $Undo -and -not $SkipLauncher -and $kind -ne 'phone') {
    Step 'Clean home screen'
    if (-not $LauncherApk) {
        $LauncherApk = Join-Path $Work 'launcher.apk'
        try {
            Say '   Downloading the clean home screen...'
            Save-Url $LauncherUrl $LauncherApk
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
        }
        if ($result -eq 'ok' -or $result -eq 'newer') {
            # Started as a plain app first (not as Home, see the clean-up project's installer, #1274): a launcher
            # that does not start, or does not stay running, is never made Home. No -W: with the screen off it
            # waits for a first frame that never comes.
            [void](Sh 'input keyevent KEYCODE_WAKEUP')
            $start = Sh "am start -n $LauncherHome"
            $running = ''
            if ($start -notmatch '(?m)^Error') {
                for ($i = 0; $i -lt 10 -and -not $running; $i++) { Start-Sleep -Seconds 1; $running = Sh "pidof $LauncherPkg" }
                if ($running) { Start-Sleep -Seconds 3; $running = Sh "pidof $LauncherPkg" }
            }
            if ($result -eq 'newer') { Done 'The home screen on the box is already newer than this kit' }
            if (-not $running) {
                Note "The clean home screen is installed but did not start. ($start)"
                # If an earlier run of this kit turned Google's home screen off, the box would be left with a Home
                # that does not work: turn it back on (turning on an app that is on is harmless).
                Invoke-HomeRescue
            } else {
                if ($result -eq 'ok') {
                    [void](Sh "pm grant $LauncherPkg android.permission.ACCESS_FINE_LOCATION 2>/dev/null; cmd package compile -m speed -f $LauncherPkg")
                    if ($hadIt) { Done 'Clean home screen updated' } else { Done 'Clean home screen installed' }
                }
                $launcherReady = $true
            }
        } elseif ($result -eq 'other-key') {
            Note 'A clean home screen built on a different computer is on this box, so it could not be updated. It was left alone: replacing it means uninstalling it, which loses its data.'
        } elseif ($result -eq 'too-old') {
            Note "The clean home screen needs Android 8 or newer; this box has Android $release. Skipped."
        } else {
            Note 'The clean home screen could not be installed (see the line above). Nothing was removed.'
        }
    }
}

# ---------------------------------------------------------------- ads and tracking
if (-not $Undo -and -not $NoDebloat -and $kind -ne 'phone') {
    Step 'Turning off ads and tracking'
    $list = $DebloatList
    if (-not $list) {
        $list = Join-Path $Work "debloat-$kind.txt"
        try { Save-Url "$KitRelease/debloat-$kind.txt" $list }
        catch { Remove-Item $list -Force -ErrorAction SilentlyContinue; Say "   $($_.Exception.Message)" 'DarkGray' }
    }
    if (-not (Test-Path $list)) {
        Note 'The list for this box could not be downloaded, so nothing was turned off this time.'
    } else {
        $homes = Get-HomePackages
        if ($null -ne $homes -and $homeBefore -match '^([A-Za-z_][\w.]*)/' -and $homes -cnotcontains $Matches[1]) { $homes += $Matches[1] }
        $installed = Get-PackageSet
        $offBefore = Get-PackageSet '-d'
        $off = @(); $failed = @(); $unsure = @(); $refused = @(); $keptHome = @(); $already = 0; $missing = 0
        $names = @()
        if ($null -eq $homes -and $sdk -gt 0 -and $sdk -lt 24) { Note 'This box''s Android cannot say which apps are home screens, so nothing was turned off.' }
        elseif ($null -eq $homes) { Note 'The box gave no clear answer about its home screens, so nothing was turned off this time.' }
        elseif ($null -eq $installed -or $null -eq $offBefore) { Note 'The box gave no clear answer, so nothing was turned off this time.' }
        else { $names = Read-List $list }
        foreach ($p in $names) {
            $why = Get-RefusedReason $p
            if ($why) { $refused += "$p ($why)"; continue }
            if ($homes -ccontains $p) { $keptHome += $p; continue }
            if (-not $installed.Contains($p)) { $missing++; continue }
            if ($offBefore.Contains($p)) { $already++; continue }
            $r = Disable-Package $p
            if ($r -eq 'ok') { $off += $p }
            elseif ($r -eq 'unknown') { $unsure += $p }
            else { $failed += $p; Say "   ${p}: $r" 'DarkGray' }
        }
        if ($off) { Done "Turned off $($off.Count): $($off -join ', ')" }
        elseif ($names) { Done 'Nothing new to turn off' }
        if ($unsure) { Note "No clear answer from the box about: $($unsure -join ', '). They are on its record, so -Undo covers them; run the line again to check." }
        if ($already -or $missing) { Say "   Already off: $already. Not on this box: $missing." 'DarkGray' }
        if ($failed) { Note "This box would not turn these off, so they stay on: $($failed -join ', ')" }
        if ($refused) { Note "Left on, as the box needs them: $($refused -join ', ')" }
        if ($keptHome) { Note "Kept on because they are home screens: $($keptHome -join ', ')" }
    }
    Remove-Item (Join-Path $Work "debloat-$kind.txt") -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- Home button
if ($launcherReady) {
    Step 'Home button'
    if ($kind -eq 'firetv') {
        Note 'Fire TV keeps Amazon''s home screen for the Home button. The clean home screen is in Your Apps & Channels.'
    } elseif ($kind -eq 'googletv') {
        # On Google TV the next Home candidate after Google's own is the setup wizard, which can restart the box
        # over and over (CleanYourTV launcher/build-and-install.sh); turning that off can take the box off Wi-Fi.
        Note 'Google TV keeps its own home screen for the Home button. The clean home screen is in Apps.'
    } elseif ($NoHome) {
        Note 'Home button left as it was (-NoHome).'
    } elseif ($homeBefore -and $homeBefore -notlike "$LauncherPkg/*" -and $homeBefore -notlike "$StockLauncher/*" -and -not (Test-Chooser $homeBefore) -and $homeBefore -notlike '*/*FallbackHome') {
        Note "The Home button opens this box's own home screen ($homeBefore), and it was left that way. The clean home screen is in Apps."
    } else {
        # Google's Android TV home screen outranks any other, so Home moves only once it is off. It is turned off
        # after the clean one is running, Home is set after that (Android forgets the choice whenever the set of
        # home screens changes), and if Home then is not the clean one, the stock one goes back on at once.
        $turnedOff = $false
        $go = $true
        if ($homeBefore -like "$StockLauncher/*") {
            $nowOff = Get-PackageSet '-d'
            if ($null -eq $nowOff) {
                $go = $false; Note 'The box gave no clear answer, so Home was left as it was.'
            } elseif (-not $nowOff.Contains($StockLauncher)) {
                $r = Disable-Package $StockLauncher -StockHome
                # 'unknown' goes on too: the check below decides, and putting it back on is harmless if it never went off
                if ($r -eq 'ok' -or $r -eq 'unknown') { $turnedOff = $true }
                else { $go = $false; Note "The box would not turn its own home screen off ($r), so Home was left as it was." }
            }
        }
        if ($go) {
            $setOut = Sh "cmd package set-home-activity --user 0 $LauncherHome"
            $homeNow = Home-Now
            $chooser = $false
            if ((Test-Chooser $homeNow) -and $setOut -match 'Success') {
                $claimants = Sh 'cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME'
                $chooser = $claimants -match ('(?m)^\s*' + [regex]::Escape($LauncherPkg) + '/')
            }
            if ($homeNow -like "$LauncherPkg/*") {
                Done 'The Home button opens the clean home screen'
                [void](Sh 'input keyevent KEYCODE_HOME')
            } elseif ($chooser) {
                Note 'Pressing Home may ask which home screen to use the first time: pick the clean one, then "Always".'
                [void](Sh 'input keyevent KEYCODE_HOME')
            } else {
                if ($turnedOff) {
                    Restore-StockHome
                } elseif ($homeBefore -match '^[\w.]+/[\w.$]+$' -and $homeBefore -notlike "$LauncherPkg/*" -and -not (Test-Chooser $homeBefore)) {
                    [void](Sh "cmd package set-home-activity --user 0 $homeBefore")
                }
                if (-not $homeNow) {
                    $script:HomeUnsure = $true
                    Note 'The box stopped answering while Home was being switched. Run the line again when it is back; -Undo puts the old home screen back.'
                } else {
                    Note "This box keeps its own home screen for the Home button ($(Home-Now)). The clean one is installed and opens from the Apps row."
                }
                [void](Sh 'input keyevent KEYCODE_HOME')
            }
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
} elseif ($script:HomeUnsure) {
    [void](Adb @('disconnect', $script:Target) 15)
    Note 'Debugging was left on so this can be run again to fix the Home button. Run the same line again; a run that ends cleanly switches it off.'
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
