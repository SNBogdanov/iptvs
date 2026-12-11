<#
.SYNOPSIS
    Checks and installs everything iptvs needs to build on Windows (Android + Windows).

.DESCRIPTION
    One command from a bare Windows box to a working build toolchain. Every
    component is detected first (local installs in `..\_tools` included, not just
    what is on PATH), missing ones are installed, and the same detection runs
    again at the end so the report says what is really there:

      git + git lfs          Windows + Android (the Android libmpv AAR is in LFS)
      Flutter 3.47.5 stable  the version CI pins (README / build.yml)
      Visual Studio + VC     `flutter build windows` (MSVC, Windows SDK, CMake)
      JDK 17+ (21 for CI)    Gradle / Android
      Android SDK            cmdline-tools, platform-tools, android-36, build-tools 36
      .NET SDK 8+             only to host the WiX tool
      WiX v4 + UI/Util       only for the MSI (`build-installer.ps1`)

    OS packages come from winget and need an administrator: when something is
    missing and the shell is not elevated, the script re-launches itself with a
    UAC prompt and reports from its log afterwards. Flutter, the Android SDK and
    WiX are plain downloads/tools and do not need elevation.

    It is idempotent: an already complete machine is only reported.

.EXAMPLE
    .\setup-build-env.ps1
    Detect, install what is missing (UAC if needed), verify.

.EXAMPLE
    .\setup-build-env.ps1 -CheckOnly
    Report only - nothing is downloaded or installed.

.EXAMPLE
    .\setup-build-env.ps1 -SkipInstaller -FlutterRoot D:\flutter
    Toolchain for app builds only, Flutter elsewhere.
#>
[CmdletBinding()]
param(
    # Report the state and change nothing.
    [switch] $CheckOnly,

    # Never re-launch elevated: install nothing that needs an administrator and
    # report it as missing instead.
    [switch] $NoElevate,

    # Skip the MSI toolchain (.NET SDK + WiX). Not needed for app builds.
    [switch] $SkipInstaller,

    # Where Flutter goes when it has to be installed. An already installed copy
    # elsewhere is used as is.
    [string] $FlutterRoot = 'C:\flutter',

    # Android SDK root. Default: ANDROID_HOME, else ..\_tools\android-sdk.
    [string] $SdkRoot = '',

    # Where project-local tools live. Default: ..\_tools (beside the repo).
    [string] $ToolsRoot = '',

    # Transcript path. Default: <ToolsRoot>\logs\build-env-<timestamp>.log
    [string] $LogPath = '',

    # Set by the elevated re-launch; do not pass by hand.
    [switch] $ElevatedRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ---- Constants ------------------------------------------------------------
$FlutterVersion = '3.47.5'
$MinJavaMajor = 17
$MinDotnetSdkMajor = 8
$AndroidPlatform = '36'
$AndroidBuildTools = '36.0.0'
$CommandLineToolsUrl = 'https://dl.google.com/android/repository/commandlinetools-win-13114758_latest.zip'

$repo = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ToolsRoot)) {
    $ToolsRoot = [System.IO.Path]::GetFullPath((Join-Path $repo '..\_tools'))
}
if ([string]::IsNullOrWhiteSpace($SdkRoot)) {
    $SdkRoot = if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_HOME)) { $env:ANDROID_HOME }
    elseif (-not [string]::IsNullOrWhiteSpace($env:ANDROID_SDK_ROOT)) { $env:ANDROID_SDK_ROOT }
    else { Join-Path $ToolsRoot 'android-sdk' }
}
if ([string]::IsNullOrWhiteSpace($LogPath)) {
    $LogPath = Join-Path $ToolsRoot ('logs\build-env-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
$logDir = Split-Path -Parent $LogPath
if (-not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

function Write-Section([string] $Message) {
    Write-Host ''
    Write-Host "== $Message" -ForegroundColor Cyan
}

function Write-Ok([string] $Message) {
    Write-Host "  [ok]      $Message" -ForegroundColor Green
}

function Write-Missing([string] $Message) {
    Write-Host "  [missing] $Message" -ForegroundColor Yellow
}

function Write-Note([string] $Message) {
    Write-Host "  [note]    $Message" -ForegroundColor DarkGray
}

function Get-CommandPath([string] $Name) {
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -ne $command) { return $command.Source }
    return $null
}

# Native tools report versions on stderr (`java -version`, `wix --version`), and
# PowerShell turns that into error records - a probe must not die on it.
function Get-NativeText([scriptblock] $Block) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        return ((& $Block 2>&1 | Out-String).Trim())
    } catch {
        return ''
    } finally {
        $ErrorActionPreference = $previous
    }
}

function Invoke-Native {
    param([string] $What, [scriptblock] $Block)
    Write-Host "  -> $What"
    $global:LASTEXITCODE = 0
    & $Block
    if ($LASTEXITCODE -ne 0) {
        throw "$What failed (exit code $LASTEXITCODE)"
    }
}

function Install-WingetPackage {
    param([string] $Id, [string] $Override = '')
    $winget = Get-CommandPath 'winget'
    if (-not $winget) {
        throw 'winget is not available - install "App Installer" from the Microsoft Store (or run the installer by hand) and re-run'
    }
    $wingetArgs = @(
        'install', '--id', $Id, '-e', '--source', 'winget',
        '--accept-package-agreements', '--accept-source-agreements',
        '--disable-interactivity', '--silent'
    )
    if (-not [string]::IsNullOrWhiteSpace($Override)) {
        $wingetArgs += @('--override', $Override)
    }
    # 0 = installed, 0x8A150061 / -1978335135 = already installed: both are fine.
    $global:LASTEXITCODE = 0
    & $winget @wingetArgs
    $code = $LASTEXITCODE
    if ($code -ne 0 -and $code -ne -1978335135 -and $code -ne 2316632185) {
        throw "winget install $Id failed (exit code $code)"
    }
}

function Add-PersistedPath([string] $Directory) {
    if ([string]::IsNullOrWhiteSpace($Directory) -or -not (Test-Path -LiteralPath $Directory -PathType Container)) { return }
    $current = [Environment]::GetEnvironmentVariable('PATH', 'User')
    $entries = @()
    if (-not [string]::IsNullOrWhiteSpace($current)) { $entries = $current -split ';' }
    if ($entries -notcontains $Directory) {
        [Environment]::SetEnvironmentVariable('PATH', (($entries + $Directory) -join ';').TrimStart(';'), 'User')
        Write-Note "PATH (user) += $Directory"
    }
    # Make it effective in this process too, so the verification below sees it.
    if (($env:PATH -split ';') -notcontains $Directory) { $env:PATH = "$env:PATH;$Directory" }
}

# ---- Detection ------------------------------------------------------------
# Every probe answers "is this usable here, and where": project-local installs
# (`..\_tools`) count exactly like global ones, because that is how this machine
# is set up (Android SDK and WiX live there).

function Get-GitState {
    $exe = Get-CommandPath 'git'
    if (-not $exe) { return @{ Ok = $false; Where = 'not found'; Detail = @{ Git = $false; Lfs = $false } } }
    $version = (& git --version) -replace '^git version\s*', ''
    $lfs = $null
    try { $lfs = (& git lfs version 2>$null) -join ' ' } catch { $lfs = $null }
    $hasLfs = -not [string]::IsNullOrWhiteSpace($lfs)
    return @{
        Ok     = $hasLfs
        Where  = "$exe (git $version$(if ($hasLfs) { ', lfs ok' } else { ', LFS MISSING' }))"
        Detail = @{ Git = $true; Lfs = $hasLfs }
    }
}

function Get-FlutterState {
    $exe = Get-CommandPath 'flutter'
    $candidates = @()
    if ($exe) { $candidates += $exe }
    $candidates += @((Join-Path $FlutterRoot 'bin\flutter.bat'), (Join-Path $ToolsRoot 'flutter\bin\flutter.bat'))
    foreach ($candidate in $candidates) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        try {
            $out = Get-NativeText { & $candidate --version --suppress-analytics }
            if ($out -match 'Flutter\s+(\d+\.\d+\.\d+)') {
                return @{ Ok = $true; Where = "$candidate (Flutter $($Matches[1]))"; Version = $Matches[1]; Exe = $candidate }
            }
        } catch {
            continue
        }
    }
    return @{ Ok = $false; Where = 'not found'; Exe = $null }
}

function Get-VisualStudioState {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) {
        return @{ Ok = $false; Where = 'vswhere not found (Visual Studio installer missing)' }
    }
    $path = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath) -join ''
    if ([string]::IsNullOrWhiteSpace($path)) {
        return @{ Ok = $false; Where = 'Visual Studio without the C++ (VC.Tools) workload' }
    }
    $display = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property displayName) -join ''
    return @{ Ok = $true; Where = "$path ($display)" }
}

function Get-JavaState {
    $java = $null
    if (-not [string]::IsNullOrWhiteSpace($env:JAVA_HOME)) {
        $candidate = Join-Path $env:JAVA_HOME 'bin\java.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $java = $candidate }
    }
    if (-not $java) { $java = Get-CommandPath 'java' }
    if (-not $java) { return @{ Ok = $false; Where = 'no javapath and JAVA_HOME is empty' } }
    $versionText = Get-NativeText { & $java -version }
    $major = 0
    if ($versionText -match 'version\s+"(?:1\.)?(\d+)') { $major = [int] $Matches[1] }
    $ok = $major -ge $MinJavaMajor
    return @{ Ok = $ok; Where = "$java (Java $major)"; Major = $major }
}

function Get-AndroidSdkState {
    $adb = Join-Path $SdkRoot 'platform-tools\adb.exe'
    $sdkmanager = Get-ChildItem -LiteralPath (Join-Path $SdkRoot 'cmdline-tools') -Recurse -Filter 'sdkmanager.bat' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    $platforms = @(Get-ChildItem -LiteralPath (Join-Path $SdkRoot 'platforms') -Directory -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Name)
    $buildTools = @(Get-ChildItem -LiteralPath (Join-Path $SdkRoot 'build-tools') -Directory -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Name)
    $hasAdb = Test-Path -LiteralPath $adb -PathType Leaf
    $hasSdkManager = $null -ne $sdkmanager
    $hasPlatform = $platforms -contains "android-$AndroidPlatform"
    $hasBuildTools = $buildTools -contains $AndroidBuildTools
    $ok = $hasAdb -and $hasSdkManager -and $hasPlatform -and $hasBuildTools
    $parts = @()
    if ($hasAdb) { $parts += 'platform-tools' } else { $parts += 'platform-tools MISSING' }
    if ($hasSdkManager) { $parts += 'cmdline-tools' } else { $parts += 'cmdline-tools MISSING' }
    if ($hasPlatform) { $parts += "android-$AndroidPlatform" } else { $parts += "android-$AndroidPlatform MISSING" }
    if ($hasBuildTools) { $parts += "build-tools $AndroidBuildTools" } else { $parts += "build-tools $AndroidBuildTools MISSING" }
    return @{ Ok = $ok; Where = "$SdkRoot ($($parts -join ', '))"; SdkManager = if ($hasSdkManager) { $sdkmanager.FullName } else { $null } }
}

function Get-DotnetState {
    $exe = Get-CommandPath 'dotnet'
    if (-not $exe) { return @{ Ok = $false; Where = 'not found' } }
    $sdks = @()
    try {
        $sdks = @((& dotnet --list-sdks 2>$null) | ForEach-Object { [int](($_ -split '\.')[0]) })
    } catch { }
    $best = if ($sdks.Count -gt 0) { ($sdks | Measure-Object -Maximum).Maximum } else { 0 }
    return @{ Ok = ($best -ge $MinDotnetSdkMajor); Where = "$exe (SDK $best)"; Major = $best }
}

function Get-WixState {
    $candidates = @(
        (Get-CommandPath 'wix.exe'),
        (Join-Path $ToolsRoot 'wix4\wix.exe'),
        (Join-Path $env:USERPROFILE '.dotnet\tools\wix.exe')
    )
    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            $version = Get-NativeText { & $candidate --version }
            # v5+ moved to the OSMF EULA; the packaging template targets v4.
            return @{ Ok = ($version -match '^4\.'); Where = "$candidate ($version)"; Exe = $candidate }
        }
    }
    return @{ Ok = $false; Where = 'not found'; Exe = $null }
}

# ---- Installers -----------------------------------------------------------
function Install-Git {
    Write-Section 'Installing Git (winget Git.Git)'
    Install-WingetPackage -Id 'Git.Git'
}

function Install-VisualStudio {
    Write-Section 'Installing Visual Studio Build Tools with the C++ workload (this takes a while)'
    $override = '--quiet --wait --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended'
    Install-WingetPackage -Id 'Microsoft.VisualStudio.2022.BuildTools' -Override $override
}

function Install-Java {
    Write-Section "Installing Temurin JDK 21 (AGP/Gradle; $MinJavaMajor+ is accepted)"
    Install-WingetPackage -Id 'EclipseAdoptium.Temurin.21.JDK'
    # winget sets JAVA_HOME machine-wide; pick it up for this process as well.
    $machine = [Environment]::GetEnvironmentVariable('JAVA_HOME', 'Machine')
    if (-not [string]::IsNullOrWhiteSpace($machine)) { $env:JAVA_HOME = $machine }
}

function Install-Dotnet {
    Write-Section 'Installing the .NET SDK (hosts the WiX tool)'
    Install-WingetPackage -Id 'Microsoft.DotNet.SDK.8'
}

function Install-Flutter {
    Write-Section "Installing Flutter $FlutterVersion (stable, the CI pin)"
    $zip = Join-Path $env:TEMP "flutter_windows_$FlutterVersion-stable.zip"
    $url = "https://storage.googleapis.com/flutter_infra_release/releases/stable/windows/flutter_windows_$FlutterVersion-stable.zip"
    Write-Host "  -> downloading $url"
    Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
    $parent = Split-Path -Parent $FlutterRoot
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    if (Test-Path -LiteralPath $FlutterRoot) { Remove-Item -LiteralPath $FlutterRoot -Recurse -Force }
    Write-Host "  -> expanding to $parent"
    Expand-Archive -LiteralPath $zip -DestinationPath $parent -Force
    $expanded = Join-Path $parent 'flutter'
    if ($expanded -ne $FlutterRoot) {
        Move-Item -LiteralPath $expanded -Destination $FlutterRoot -Force
    }
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    Add-PersistedPath (Join-Path $FlutterRoot 'bin')
}

function Install-AndroidSdk {
    Write-Section "Installing the Android SDK into $SdkRoot"
    if (-not (Test-Path -LiteralPath $SdkRoot)) { New-Item -ItemType Directory -Path $SdkRoot -Force | Out-Null }

    $sdkManager = Get-ChildItem -LiteralPath (Join-Path $SdkRoot 'cmdline-tools') -Recurse -Filter 'sdkmanager.bat' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $sdkManager) {
        Write-Host "  -> downloading $CommandLineToolsUrl"
        $zip = Join-Path $env:TEMP 'commandlinetools-win.zip'
        Invoke-WebRequest -Uri $CommandLineToolsUrl -OutFile $zip -UseBasicParsing
        $temp = Join-Path $env:TEMP ('cmdline-tools-' + [guid]::NewGuid().ToString('N'))
        Expand-Archive -LiteralPath $zip -DestinationPath $temp -Force
        $latest = Join-Path $SdkRoot 'cmdline-tools\latest'
        if (Test-Path -LiteralPath $latest) { Remove-Item -LiteralPath $latest -Recurse -Force }
        New-Item -ItemType Directory -Path (Split-Path -Parent $latest) -Force | Out-Null
        Move-Item -LiteralPath (Join-Path $temp 'cmdline-tools') -Destination $latest -Force
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
        $sdkManager = Get-Item -LiteralPath (Join-Path $latest 'bin\sdkmanager.bat')
    }

    $sdkManagerPath = $sdkManager.FullName
    Write-Host '  -> accepting the SDK licences'
    # sdkmanager asks one question per licence; 'y' twenty times is the
    # documented way to answer them all without a prompt.
    1..20 | ForEach-Object { 'y' } | & $sdkManagerPath "--sdk_root=$SdkRoot" --licenses | Out-Null
    Write-Host "  -> installing platform-tools, platforms;android-$AndroidPlatform, build-tools;$AndroidBuildTools"
    Invoke-Native 'sdkmanager --install' {
        & $sdkManagerPath "--sdk_root=$SdkRoot" --install 'platform-tools' "platforms;android-$AndroidPlatform" "build-tools;$AndroidBuildTools"
    }
}

function Install-Wix {
    Write-Section 'Installing WiX v4 (MSI packaging) with the UI/Util extensions'
    $toolPath = Join-Path $ToolsRoot 'wix4'
    # `install` when absent, `update` when a copy is already there (and possibly
    # a newer major, which the template does not support).
    $global:LASTEXITCODE = 0
    if (Test-Path -LiteralPath (Join-Path $toolPath 'wix.exe')) {
        & dotnet tool update wix --version '4.*' --tool-path $toolPath
    } else {
        & dotnet tool install wix --version '4.*' --tool-path $toolPath
    }
    if ($LASTEXITCODE -ne 0) { throw "dotnet tool install wix failed (exit code $LASTEXITCODE)" }
    $wix = Join-Path $toolPath 'wix.exe'
    foreach ($extension in @('WixToolset.UI.wixext/4.*', 'WixToolset.Util.wixext/4.*')) {
        Write-Host "  -> wix extension add $extension"
        $global:LASTEXITCODE = 0
        & $wix extension add -g $extension
        if ($LASTEXITCODE -ne 0) { throw "wix extension add $extension failed (exit code $LASTEXITCODE)" }
    }
}

# ---- Elevation ------------------------------------------------------------
function Test-NeedsElevation($git, $vs, $java, $dotnetState) {
    if (-not $git.Ok -and -not $git.Detail.Git) { return $true }
    if (-not $vs.Ok) { return $true }
    if (-not $java.Ok) { return $true }
    if (-not $SkipInstaller -and -not $dotnetState.Ok) { return $true }
    return $false
}

function Start-ElevatedRun {
    $forward = @()
    if ($SkipInstaller) { $forward += '-SkipInstaller' }
    if ($NoElevate) { $forward += '-NoElevate' }
    if ($FlutterRoot -ne 'C:\flutter') { $forward += @('-FlutterRoot', "`"$FlutterRoot`"") }
    if (-not [string]::IsNullOrWhiteSpace($SdkRoot)) { $forward += @('-SdkRoot', "`"$SdkRoot`"") }
    $forward += @('-ToolsRoot', "`"$ToolsRoot`"", '-LogPath', "`"$LogPath`"", '-ElevatedRun')
    Write-Section 'Administrator rights are needed for the OS packages - opening an elevated copy (UAC)'
    Write-Host "  log: $LogPath"
    $process = Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -PassThru -ArgumentList (
        @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"") + $forward
    )
    return $process.ExitCode
}

# ---- Main -----------------------------------------------------------------
$transcript = $null
try {
    try { Start-Transcript -LiteralPath $LogPath -Force | Out-Null; $transcript = $true } catch { $transcript = $false }

    Write-Section 'iptvs build environment'
    Write-Host "  repo:   $repo"
    Write-Host "  tools:  $ToolsRoot"
    Write-Host "  sdk:    $SdkRoot"
    Write-Host "  admin:  $isAdmin$(if ($ElevatedRun) { ' (elevated run)' })"
    Write-Host "  mode:   $(if ($CheckOnly) { 'check only' } else { 'install missing' })"

    $git = Get-GitState
    $flutter = Get-FlutterState
    $vs = Get-VisualStudioState
    $java = Get-JavaState
    $android = Get-AndroidSdkState
    $dotnetState = Get-DotnetState
    $wix = Get-WixState

    Write-Section 'Detected'
    if ($git.Ok) { Write-Ok "git + lfs:      $($git.Where)" } else { Write-Missing "git + lfs:      $($git.Where)" }
    if ($flutter.Ok) { Write-Ok "flutter:        $($flutter.Where)" } else { Write-Missing 'flutter:        not found' }
    if ($flutter.Ok -and $flutter.Version -ne $FlutterVersion) {
        Write-Note "flutter $($flutter.Version) is installed, CI pins $FlutterVersion - a build may differ; pass -FlutterRoot to a $FlutterVersion copy if that matters"
    }
    if ($vs.Ok) { Write-Ok "visual studio:  $($vs.Where)" } else { Write-Missing "visual studio:  $($vs.Where)" }
    if ($java.Ok) { Write-Ok "java:           $($java.Where)" } else { Write-Missing "java:           $($java.Where)" }
    if ($android.Ok) { Write-Ok "android sdk:    $($android.Where)" } else { Write-Missing "android sdk:    $($android.Where)" }
    if ($SkipInstaller) {
        Write-Note 'installer toolchain: skipped (-SkipInstaller)'
    } else {
        if ($dotnetState.Ok) { Write-Ok "dotnet:         $($dotnetState.Where)" } else { Write-Missing "dotnet:         $($dotnetState.Where)" }
        if ($wix.Ok) { Write-Ok "wix:            $($wix.Where)" } else { Write-Missing "wix:            $($wix.Where)" }
    }

    $missing = @()
    if (-not $git.Ok) { $missing += 'git' }
    if (-not $flutter.Ok) { $missing += 'flutter' }
    if (-not $vs.Ok) { $missing += 'visual studio' }
    if (-not $java.Ok) { $missing += 'java' }
    if (-not $android.Ok) { $missing += 'android sdk' }
    if (-not $SkipInstaller -and -not $dotnetState.Ok) { $missing += 'dotnet' }
    if (-not $SkipInstaller -and -not $wix.Ok) { $missing += 'wix' }

    if ($CheckOnly) {
        Write-Section 'Summary'
        if ($missing.Count -eq 0) {
            Write-Ok 'everything needed to build is installed'
            exit 0
        }
        Write-Missing ("missing: " + ($missing -join ', '))
        Write-Note 'run again without -CheckOnly to install them'
        exit 1
    }

    if ($missing.Count -eq 0) {
        Write-Section 'Nothing to install'
    }

    # OS packages first: they need the administrator, and the elevated run
    # installs *everything*, then re-runs this detection at the end.
    if (-not $isAdmin -and -not $NoElevate -and (Test-NeedsElevation $git $vs $java $dotnetState)) {
        $code = Start-ElevatedRun
        Write-Section 'After the elevated run'
        $git = Get-GitState
        $flutter = Get-FlutterState
        $vs = Get-VisualStudioState
        $java = Get-JavaState
        $android = Get-AndroidSdkState
        $dotnetState = Get-DotnetState
        $wix = Get-WixState
        if ($code -ne 0) {
            Write-Host "  the elevated run exited with $code - see its log above"
        }
    } else {
        if (-not $git.Detail.Git) { Install-Git; $git = Get-GitState }
        if (-not $vs.Ok) { Install-VisualStudio; $vs = Get-VisualStudioState }
        if (-not $java.Ok) { Install-Java; $java = Get-JavaState }
        if (-not $SkipInstaller -and -not $dotnetState.Ok) { Install-Dotnet; $dotnetState = Get-DotnetState }
    }

    # ---- Tools that need no elevation ------------------------------------
    if (-not (Get-GitState).Ok) {
        Write-Note 'git is still missing: Flutter, the Android SDK and WiX below do not need it, but the repo does'
    } elseif ($git.Detail) {
        Invoke-Native 'git lfs install' { git lfs install }
    }

    if (-not $flutter.Ok) {
        Install-Flutter
        $flutter = Get-FlutterState
    }
    if ($flutter.Ok) {
        $flutterExe = $flutter.Exe
        if (-not [string]::IsNullOrWhiteSpace($flutterExe) -and (Test-Path -LiteralPath $flutterExe)) {
            Add-PersistedPath (Split-Path -Parent $flutterExe)
            Invoke-Native 'flutter config --enable-windows-desktop --enable-android' {
                & $flutterExe config --enable-windows-desktop --enable-android
            }
            Invoke-Native "flutter config --android-sdk $SdkRoot" { & $flutterExe config --android-sdk $SdkRoot }
        }
    }

    if (-not (Get-AndroidSdkState).Ok) { Install-AndroidSdk }
    $android = Get-AndroidSdkState
    [Environment]::SetEnvironmentVariable('ANDROID_HOME', $SdkRoot, 'User')
    [Environment]::SetEnvironmentVariable('ANDROID_SDK_ROOT', $SdkRoot, 'User')
    $env:ANDROID_HOME = $SdkRoot
    $env:ANDROID_SDK_ROOT = $SdkRoot
    Add-PersistedPath (Join-Path $SdkRoot 'platform-tools')
    Add-PersistedPath (Join-Path $SdkRoot 'cmdline-tools\latest\bin')

    if (-not $SkipInstaller) {
        if (-not (Get-WixState).Ok) {
            if (-not (Get-DotnetState).Ok) {
                Write-Missing 'WiX needs the .NET SDK, which is not installed - re-run elevated (or without -NoElevate)'
            } else {
                Install-Wix
            }
        }
        $wixExe = (Get-WixState).Exe
        if (-not [string]::IsNullOrWhiteSpace($wixExe)) { Add-PersistedPath (Split-Path -Parent $wixExe) }
    }

    # ---- Verify ----------------------------------------------------------
    Write-Section 'Verified'
    $git = Get-GitState
    $flutter = Get-FlutterState
    $vs = Get-VisualStudioState
    $java = Get-JavaState
    $android = Get-AndroidSdkState
    $dotnetState = Get-DotnetState
    $wix = Get-WixState

    $rows = @(
        [pscustomobject]@{ Component = 'git + lfs'; Ok = $git.Ok; Detail = $git.Where },
        [pscustomobject]@{ Component = "flutter $FlutterVersion"; Ok = $flutter.Ok; Detail = $flutter.Where },
        [pscustomobject]@{ Component = 'visual studio (C++)'; Ok = $vs.Ok; Detail = $vs.Where },
        [pscustomobject]@{ Component = 'java'; Ok = $java.Ok; Detail = $java.Where },
        [pscustomobject]@{ Component = 'android sdk'; Ok = $android.Ok; Detail = $android.Where }
    )
    if (-not $SkipInstaller) {
        $rows += [pscustomobject]@{ Component = 'dotnet sdk'; Ok = $dotnetState.Ok; Detail = $dotnetState.Where }
        $rows += [pscustomobject]@{ Component = 'wix v4'; Ok = $wix.Ok; Detail = $wix.Where }
    }
    $rows | Format-Table -AutoSize -Wrap | Out-String | Write-Host

    $stillMissing = @($rows | Where-Object { -not $_.Ok } | Select-Object -ExpandProperty Component)

    if ($git.Ok -and $flutter.Ok) {
        Write-Section 'flutter doctor (summary)'
        $doctor = Get-NativeText { & flutter doctor }
        if ([string]::IsNullOrWhiteSpace($doctor)) {
            Write-Note 'flutter doctor produced no output'
        } else {
            ($doctor -split "`n" | Where-Object { $_ -match '^\[[^\]]+\]' }) | ForEach-Object { Write-Host "  $($_.Trim())" }
        }
    }

    Write-Section 'Summary'
    if ($stillMissing.Count -eq 0) {
        Write-Ok 'the toolchain is complete'
        Write-Host ''
        Write-Host '  Next:'
        Write-Host '    git lfs install && git lfs pull     # once per clone (the Android AAR lives in LFS)'
        Write-Host '    .\build-windows.ps1                 # Windows payload + freshness gate'
        Write-Host '    .\build-android.ps1                 # iteration APK'
        Write-Host '    .\build-installer.ps1 -BuildFirst   # MSI (WiX)'
        Write-Host ''
        Write-Host '  Open a new shell (or sign out/in) so the persisted PATH and JAVA_HOME/ANDROID_HOME apply.'
        if (-not $isAdmin) {
            Write-Host '  OS packages installed without elevation take effect in a new session.'
        }
    } else {
        Write-Missing ("still missing: " + ($stillMissing -join ', '))
    }
    Write-Host "  log: $LogPath"
} finally {
    if ($transcript) { try { Stop-Transcript | Out-Null } catch { } }
}

if ($stillMissing.Count -eq 0) { exit 0 }
exit 1
