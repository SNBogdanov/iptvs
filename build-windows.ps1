<#
.SYNOPSIS
    Builds the iptvs Windows release payload.

.DESCRIPTION
    One action, one command: pub get, analyze, the tests you name, the Windows
    release build with the cloud defines, and the **verification gate** from
    CLAUDE.md - `data\app.so` is only proof of fresh Dart code when its SHA-256
    matches a content-keyed AOT in `.dart_tool\flutter_build\*\app.so`, because
    Flutter caches AOT by content and keeps the original mtime.

    The artifact is `build\windows\x64\runner\Release\` - what the deploy step
    copies into `C:\Program Files\IPTVS`. Use .\build-installer.ps1 to wrap it in
    an MSI.

    The whole chain runs under the shared build lock (one build at a time across
    every project), which the script takes and releases itself.

.EXAMPLE
    .\build-windows.ps1

.EXAMPLE
    .\build-windows.ps1 -Tests test/next_video_policy_test.dart,test/vod_step_session_test.dart
#>
[CmdletBinding()]
param(
    # `flutter test` targets to run before building (none by default).
    [string[]] $Tests = @(),

    # Skip `flutter analyze` (not recommended).
    [switch] $SkipAnalyze,

    # Build without the cloud defines even when dart_define.json is missing.
    [switch] $AllowNoCloud
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = $PSScriptRoot
$lockScript = 'C:\Users\SERGEYBO\.config\opencode\bin\build-lock.ps1'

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
if (-not (Test-Path -LiteralPath $lockScript -PathType Leaf)) {
    $bin = Split-Path -Parent $lockScript
    $copy = Join-Path $bin 'build-lock.copy.ps1'
    if (-not (Test-Path -LiteralPath $copy -PathType Leaf)) {
        throw "build-lock.ps1 is missing and there is no build-lock.copy.ps1 to restore it from"
    }
    Copy-Item -LiteralPath $copy -Destination $lockScript
    Write-Warning "build-lock.ps1 was missing; restored from build-lock.copy.ps1"
}

Write-Step 'taking the build lock (windows)'
& powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript acquire -Project iptvs -Kind windows
if ($LASTEXITCODE -eq 2) {
    throw 'the build lock is busy - another build is running; nothing was built'
}
if ($LASTEXITCODE -ne 0) {
    throw "could not take the build lock (exit code $LASTEXITCODE)"
}

try {
    Push-Location -LiteralPath $repo

    $versionLine = (Select-String -LiteralPath (Join-Path $repo 'pubspec.yaml') -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value
    $versionName = ($versionLine -split '\+')[0]
    $buildNumber = ($versionLine -split '\+')[1]

    # ---- Cloud defines ----------------------------------------------------
    $defines = Join-Path $repo 'dart_define.json'
    $defineArgs = @()
    if (Test-Path -LiteralPath $defines -PathType Leaf) {
        $defineArgs += "--dart-define-from-file=$defines"
    } elseif (-not $AllowNoCloud) {
        throw "dart_define.json is missing: the build would ship without the cloud config (Supabase/panel). Pass -AllowNoCloud if that is intended."
    } else {
        Write-Warning 'building without dart_define.json - no cloud features in this build'
    }

    # ---- Tools ------------------------------------------------------------
    Invoke-Native 'flutter pub get' { flutter pub get }

    if (-not $SkipAnalyze) {
        Invoke-Native 'flutter analyze' { flutter analyze }
    }

    if ($Tests.Count -gt 0) {
        Invoke-Native "flutter test $($Tests -join ' ')" { flutter test @Tests }
    }

    # ---- Build ------------------------------------------------------------
    $buildArgs = @(
        'build', 'windows', '--release'
    ) + $defineArgs + @(
        '--dart-define=DISTRIBUTION_CHANNEL=development',
        # Iteration-only runtime switch: Help & about offers "Return to
        # release" instead of "Check for updates". CI releases do not pass it.
        '--dart-define=IPTVS_DEV_BUILD=true'
    )
    Invoke-Native "flutter $($buildArgs -join ' ')" { flutter @buildArgs }

    # ---- Verification gate ------------------------------------------------
    $releaseDir = Join-Path $repo 'build\windows\x64\runner\Release'
    $exe = Join-Path $releaseDir 'iptvs.exe'
    $appSo = Join-Path $releaseDir 'data\app.so'
    foreach ($needed in @($exe, $appSo)) {
        if (-not (Test-Path -LiteralPath $needed -PathType Leaf)) {
            throw "the Windows payload is incomplete: $needed is missing"
        }
    }
    $appSoHash = Get-Hash $appSo
    $aotDir = Join-Path $repo '.dart_tool\flutter_build'
    $aotHashes = @()
    if (Test-Path -LiteralPath $aotDir -PathType Container) {
        $aotHashes = @(
            Get-ChildItem -LiteralPath $aotDir -Directory |
                ForEach-Object { Join-Path $_.FullName 'app.so' } |
                Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
                ForEach-Object { Get-Hash $_ }
        )
    }
    $fresh = $aotHashes -contains $appSoHash
    if (-not $fresh) {
        throw "VERIFICATION GATE FAILED: data\app.so ($appSoHash) matches no content-keyed AOT in .dart_tool\flutter_build - the payload does not carry the current Dart code"
    }
    Write-Host 'Verification gate: FRESH OK (app.so matches a content-keyed AOT)' -ForegroundColor Green

    Write-Host ''
    Write-Host 'Windows build complete' -ForegroundColor Green
    [pscustomobject]@{
        Version      = "$versionName+$buildNumber"
        Directory    = $releaseDir
        Exe          = $exe
        ExeSha256    = (Get-Hash $exe)
        AppSo        = $appSo
        AppSoBytes   = (Get-Item -LiteralPath $appSo).Length
        AppSoSha256  = $appSoHash
        Fresh        = 'FRESH OK'
    } | Format-List | Out-String | Write-Host
    Write-Host 'Next: .\iptvs-deploy (or .\build-installer.ps1 for an MSI).' -ForegroundColor DarkGray
} finally {
    Pop-Location
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript release -Project iptvs | Out-Null
}

# Success is 0 even when the release above left its own code behind: a failed
# step throws (and exits 1) from inside the try, so reaching here means built.
exit 0
