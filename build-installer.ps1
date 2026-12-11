<#
.SYNOPSIS
    Builds the iptvs Windows MSI installer from the release payload.

.DESCRIPTION
    Wraps `tool\package_windows_msi.ps1` in one command: it checks the payload,
    optionally builds it first, packs the MSI with WiX v4 and reports the file's
    size and SHA-256.

    The version is the three-component name from `pubspec.yaml` (`1.0.9+10` ->
    `1.0.9`) because an MSI packs each field into 0..255 and compares exactly
    those three when upgrading. The product identity (`UpgradeCode`) is fixed in
    the template - never pass a different one, or an upgrade installs a second
    copy beside the old one.

    Requires WiX v4 (`wix`) on PATH; the payload must be the one from
    `.\build-windows.ps1` (use -BuildFirst, which runs it for you).

.EXAMPLE
    .\build-installer.ps1 -BuildFirst
    Build Windows, then the MSI, into build\msi\.

.EXAMPLE
    .\build-installer.ps1
    Pack the existing build\windows\x64\runner\Release payload.

.EXAMPLE
    .\build-installer.ps1 -PfxPath secrets\iptvs.pfx
    Also Authenticode-sign the MSI (password is prompted, never logged).
#>
[CmdletBinding()]
param(
    # Run .\build-windows.ps1 first (fresh payload + verification gate).
    [switch] $BuildFirst,

    # MSI product version, three numeric components. Default: pubspec's name.
    [string] $Version = '',

    # Where the MSI is written. Default: build\msi\iptvs-<version>.msi
    [string] $OutputPath = '',

    # Payload to pack. Default: the Windows release build output.
    [string] $BuildDirectory = '',

    # Optional Authenticode signing of the MSI (not needed to install).
    [string] $PfxPath = '',
    [string] $TimestampUrl = 'http://timestamp.digicert.com'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = $PSScriptRoot
$lockScript = 'C:\Users\SERGEYBO\.config\opencode\bin\build-lock.ps1'

function Write-Step([string] $Message) {
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Get-Hash([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

# ---- Version --------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($Version)) {
    $versionLine = (Select-String -LiteralPath (Join-Path $repo 'pubspec.yaml') -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value
    $Version = ($versionLine -split '\+')[0]
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "the MSI version needs exactly three numeric components (got '$Version')"
}

if ([string]::IsNullOrWhiteSpace($BuildDirectory)) {
    $BuildDirectory = Join-Path $repo 'build\windows\x64\runner\Release'
}
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $repo "build\msi\iptvs-$Version.msi"
}

# ---- Payload --------------------------------------------------------------
if ($BuildFirst) {
    # The payload build owns the build lock itself; do not hold it while it runs.
    $windowsScript = Join-Path $repo 'build-windows.ps1'
    Write-Step 'building the Windows payload first'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $windowsScript
    if ($LASTEXITCODE -ne 0) {
        throw 'the Windows build failed - no installer was packed'
    }
} elseif (-not (Test-Path -LiteralPath (Join-Path $BuildDirectory 'iptvs.exe') -PathType Leaf)) {
    throw "no Windows payload in $BuildDirectory - run .\build-windows.ps1 (or pass -BuildFirst)"
}

# ---- WiX ------------------------------------------------------------------
# WiX v4 is what the committed template targets. Resolved the same way the
# packaging tool then looks it up: `wix.exe` on PATH, else the pinned local
# install beside the other tools (`..\_tools\wix4`, `dotnet tool install wix
# --version 4.* --tool-path ...`), else the dotnet global-tool folder. The
# directory is prepended to PATH so `tool\package_windows_msi.ps1`, which does
# its own lookup, resolves the same binary.
$wixCommand = Get-Command 'wix.exe' -ErrorAction SilentlyContinue
$wixPath = if ($null -ne $wixCommand) { $wixCommand.Source } else { $null }
if (-not $wixPath) {
    $candidates = @(
        [System.IO.Path]::GetFullPath((Join-Path $repo '..\_tools\wix4\wix.exe')),
        (Join-Path $env:USERPROFILE '.dotnet\tools\wix.exe'),
        'C:\Windows\ServiceProfiles\LocalService\.dotnet\tools\wix.exe'
    )
    $wixPath = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $wixPath) {
    throw 'WiX v4 (wix.exe) not found: install it with "dotnet tool install wix --version 4.* --tool-path ..\_tools\wix4" (and add the UI/Util extensions) or "dotnet tool install --global wix --version 4.*"'
}
$env:PATH = "$(Split-Path -Parent $wixPath);$env:PATH"
Write-Step "WiX: $wixPath"

# ---- Pack -----------------------------------------------------------------
if (-not (Test-Path -LiteralPath $lockScript -PathType Leaf)) {
    $bin = Split-Path -Parent $lockScript
    $copy = Join-Path $bin 'build-lock.copy.ps1'
    if (-not (Test-Path -LiteralPath $copy -PathType Leaf)) {
        throw "build-lock.ps1 is missing and there is no build-lock.copy.ps1 to restore it from"
    }
    Copy-Item -LiteralPath $copy -Destination $lockScript
    Write-Warning "build-lock.ps1 was missing; restored from build-lock.copy.ps1"
}

Write-Step 'taking the build lock (installer)'
& powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript acquire -Project iptvs -Kind installer
if ($LASTEXITCODE -eq 2) {
    throw 'the build lock is busy - another build is running; nothing was packed'
}
if ($LASTEXITCODE -ne 0) {
    throw "could not take the build lock (exit code $LASTEXITCODE)"
}

try {
    $outDir = Split-Path -Parent $OutputPath
    if (-not (Test-Path -LiteralPath $outDir -PathType Container)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }

    $packArgs = @{
        BuildDirectory = $BuildDirectory
        Version        = $Version
        OutputPath     = $OutputPath
        TimestampUrl   = $TimestampUrl
    }
    if (-not [string]::IsNullOrWhiteSpace($PfxPath)) {
        $packArgs.PfxPath = $PfxPath
        # Prompted, never echoed or logged.
        $secure = Read-Host -AsSecureString "Password for $PfxPath"
        $packArgs.PfxPassword = [System.Net.NetworkCredential]::new('', $secure).Password
    }

    Write-Step "packing $Version from $BuildDirectory"
    & (Join-Path $repo 'tool\package_windows_msi.ps1') @packArgs

    if (-not (Test-Path -LiteralPath $OutputPath -PathType Leaf)) {
        throw "the MSI was not produced where expected: $OutputPath"
    }
    $msi = Get-Item -LiteralPath $OutputPath

    Write-Host ''
    Write-Host 'Installer complete' -ForegroundColor Green
    [pscustomobject]@{
        Version   = $Version
        Msi       = $msi.FullName
        SizeBytes = $msi.Length
        Sha256    = (Get-Hash $msi.FullName)
        Signed    = if ($PfxPath) { 'yes' } else { 'no' }
    } | Format-List | Out-String | Write-Host
} finally {
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript release -Project iptvs | Out-Null
}

# Success is 0 even when the release above left its own code behind: a failed
# step throws (and exits 1) from inside the try, so reaching here means packed.
exit 0
