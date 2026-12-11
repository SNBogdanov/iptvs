<#
.SYNOPSIS
    Builds the iptvs Android APK (iteration build by default).

.DESCRIPTION
    One action, one command: pub get, analyze, the tests you name, the APK, a
    copy into the install share, and optionally `adb install -r` on the phones.

    The default artifact is the **iteration build**: `--debug --flavor
    githubDirect` (the `.direct` package, signed with the release key) plus
    `IPTVS_DEV_BUILD=true`, which is what goes on the Note and the TV box. Use
    -Release for the signed release APK instead.

    The whole chain runs under the shared build lock (one build at a time across
    every project), which the script takes and releases itself.

.EXAMPLE
    .\build-android.ps1
    Iteration APK + copy to Y:\Install.

.EXAMPLE
    .\build-android.ps1 -Tests test/next_video_policy_test.dart -Install
    Run that test first, then build and install on the default devices.

.EXAMPLE
    .\build-android.ps1 -Release
    The signed githubDirect release APK.
#>
[CmdletBinding()]
param(
    # Release APK instead of the iteration (debug + IPTVS_DEV_BUILD) one.
    [switch] $Release,

    # Product flavor. `githubDirect` is the `.direct` package that installs over
    # the release build; `development` is a separate app id.
    [string] $Flavor = 'githubDirect',

    # `flutter test` targets to run before building (none by default).
    [string[]] $Tests = @(),

    # Skip `flutter analyze` (not recommended).
    [switch] $SkipAnalyze,

    # `adb install -r` the artifact on -Devices afterwards.
    [switch] $Install,

    # Install targets: wireless-debugging hosts or serials.
    [string[]] $Devices = @(
        'adb-RF8N30P85JJ-gTxt6H._adb-tls-connect._tcp',
        '192.168.1.143:5555'
    ),

    # Where the built APK is copied for handing out.
    [string] $InstallDir = 'Y:\Install',

    # adb binary; autodetected from the pinned SDK when omitted.
    [string] $Adb = '',

    # Build without the cloud defines even when dart_define.android.json is
    # missing (cloud features will be absent).
    [switch] $AllowNoCloud
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = $PSScriptRoot
$lockScript = 'C:\Users\SERGEYBO\.config\opencode\bin\build-lock.ps1'
$lockKind = if ($Release) { 'android-release' } else { 'android' }

function Write-Step([string] $Message) {
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Invoke-Native {
    param([string] $What, [scriptblock] $Block)
    Write-Step $What
    $global:LASTEXITCODE = 0
    & $Block
    if ($LASTEXITCODE -ne 0) {
        throw "$What failed (exit code $LASTEXITCODE)"
    }
}

function Get-Hash([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

# ---- Build lock -----------------------------------------------------------
# Restore the script from its bit-identical copy if it went missing (the lock is
# the only thing keeping two builds from overlapping in one project).
if (-not (Test-Path -LiteralPath $lockScript -PathType Leaf)) {
    $bin = Split-Path -Parent $lockScript
    $copy = Join-Path $bin 'build-lock.copy.ps1'
    if (-not (Test-Path -LiteralPath $copy -PathType Leaf)) {
        throw "build-lock.ps1 is missing and there is no build-lock.copy.ps1 to restore it from"
    }
    Copy-Item -LiteralPath $copy -Destination $lockScript
    Write-Warning "build-lock.ps1 was missing; restored from build-lock.copy.ps1"
}

Write-Step "taking the build lock ($lockKind)"
& powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript acquire -Project iptvs -Kind $lockKind
if ($LASTEXITCODE -eq 2) {
    throw 'the build lock is busy - another build is running; nothing was built'
}
if ($LASTEXITCODE -ne 0) {
    throw "could not take the build lock (exit code $LASTEXITCODE)"
}

try {
    Push-Location -LiteralPath $repo

    # ---- Version ----------------------------------------------------------
    $versionLine = (Select-String -LiteralPath (Join-Path $repo 'pubspec.yaml') -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value
    $versionName = ($versionLine -split '\+')[0]
    $buildNumber = ($versionLine -split '\+')[1]

    # ---- Cloud defines ----------------------------------------------------
    $defines = Join-Path $repo 'dart_define.android.json'
    $defineArgs = @()
    if (Test-Path -LiteralPath $defines -PathType Leaf) {
        $defineArgs += "--dart-define-from-file=$defines"
    } elseif (-not $AllowNoCloud) {
        throw "dart_define.android.json is missing: the APK would ship without the cloud config (Supabase/panel). Pass -AllowNoCloud if that is intended."
    } else {
        Write-Warning 'building without dart_define.android.json - no cloud features in this APK'
    }

    # ---- Tools ------------------------------------------------------------
    Invoke-Native 'git lfs install' { git lfs install }
    Invoke-Native 'git lfs pull (the libmpv AAR is LFS)' { git lfs pull }
    Invoke-Native 'flutter pub get' { flutter pub get }

    if (-not $SkipAnalyze) {
        Invoke-Native 'flutter analyze' { flutter analyze }
    }

    if ($Tests.Count -gt 0) {
        Invoke-Native "flutter test $($Tests -join ' ')" { flutter test @Tests }
    }

    # ---- Build ------------------------------------------------------------
    if ($Release) {
        $buildArgs = @('build', 'apk', '--release', '--flavor', $Flavor) + $defineArgs
    } else {
        $buildArgs = @('build', 'apk', '--debug', '--flavor', $Flavor) +
            $defineArgs + @('--dart-define=IPTVS_DEV_BUILD=true')
    }
    Invoke-Native "flutter $($buildArgs -join ' ')" { flutter @buildArgs }

    $mode = if ($Release) { 'release' } else { 'debug' }
    $apk = Join-Path $repo "build\app\outputs\flutter-apk\app-$($Flavor.ToLower())-$mode.apk"
    if (-not (Test-Path -LiteralPath $apk -PathType Leaf)) {
        throw "the APK was not produced where expected: $apk"
    }
    $apk = (Resolve-Path -LiteralPath $apk).Path
    $apkInfo = Get-Item -LiteralPath $apk
    $apkHash = Get-Hash $apk

    # One name for the artifact everyone passes around, the same shape the
    # release workflow uses; `+` is legal in a file name.
    $suffix = if ($Release) { 'android' } else { 'android-iteration' }
    $artifactName = "iptvs-$versionName+$buildNumber-$suffix.apk"
    $copied = $null
    if (Test-Path -LiteralPath $InstallDir -PathType Container) {
        $copied = Join-Path $InstallDir $artifactName
        Copy-Item -LiteralPath $apk -Destination $copied -Force
        if ((Get-Hash $copied) -ne $apkHash) {
            throw "the copy in $InstallDir does not match the build (SHA-256 differs)"
        }
    } else {
        Write-Warning "$InstallDir is not available - the APK stays in build\"
    }

    # ---- Install ----------------------------------------------------------
    # A device that is simply not on the network must not throw away a build
    # that already succeeded: unreachable targets are reported and skipped, and
    # only the summary at the end fails if any of them missed the install.
    $installs = @()
    $failedDevices = @()
    if ($Install) {
        if ([string]::IsNullOrWhiteSpace($Adb)) {
            $pinned = 'C:\Users\SERGEYBO\Documents\Projects\_tools\android-sdk\platform-tools\adb.exe'
            $Adb = if (Test-Path -LiteralPath $pinned -PathType Leaf) { $pinned } else { 'adb' }
        }

        function Test-DeviceOnline([string] $Serial) {
            $online = & $Adb devices |
                Select-String -Pattern ('^' + [regex]::Escape($Serial) + '\s+device$') -Quiet
            return [bool] $online
        }

        foreach ($device in $Devices) {
            if (-not (Test-DeviceOnline $device)) {
                # Wireless debugging re-advertises under the same mDNS name, so
                # a plain `adb connect` brings back a phone that went to sleep.
                Write-Step "connecting $device"
                & $Adb connect $device | Out-Null
                for ($attempt = 0; $attempt -lt 10; $attempt++) {
                    if (Test-DeviceOnline $device) { break }
                    Start-Sleep -Milliseconds 700
                }
            }
            if (-not (Test-DeviceOnline $device)) {
                Write-Warning "$device is not reachable (wireless debugging off, or the phone is asleep) - skipped"
                $failedDevices += $device
                continue
            }
            try {
                Invoke-Native "adb install -r on $device" {
                    & $Adb -s $device install -r $apk
                }
                $code = ("$(& $Adb -s $device shell "dumpsys package io.github.snbogdanov.iptvs.direct | grep -m1 versionCode")").Trim()
                $installs += [pscustomobject]@{
                    Device      = $device
                    VersionCode = $code
                }
            } catch {
                Write-Warning "$device : $($_.Exception.Message)"
                $failedDevices += $device
            }
        }
    }

    Write-Host ''
    Write-Host 'Android build complete' -ForegroundColor Green
    [pscustomobject]@{
        Version    = "$versionName+$buildNumber"
        Mode       = $mode
        Flavor     = $Flavor
        Apk        = $apk
        SizeBytes  = $apkInfo.Length
        Sha256     = $apkHash
        CopiedTo   = $copied
    } | Format-List | Out-String | Write-Host
    if ($installs.Count -gt 0) {
        $installs | Format-Table -AutoSize | Out-String | Write-Host
    }
    if (-not $Release) {
        Write-Host 'Iteration build: Help & about shows "Return to release" (IPTVS_DEV_BUILD).' -ForegroundColor DarkGray
    }
    if ($failedDevices.Count -gt 0) {
        throw "the build is fine, but the install did not reach: $($failedDevices -join ', ')"
    }
} finally {
    Pop-Location
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript release -Project iptvs | Out-Null
}

# Success is 0 even when the release above left its own code behind: a failed
# step throws (and exits 1) from inside the try, so reaching here means built.
exit 0
