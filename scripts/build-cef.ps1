<#
.SYNOPSIS
    Builds CEF (Chromium Embedded Framework) from source with the H.264/AAC
    codecs, as the first step of an own media plugin pack.

.DESCRIPTION
    Takes many hours and well over 100 GB of disk. Run it again after an
    interruption: the checkout is kept.

.EXAMPLE
    .\scripts\build-cef.ps1 -CheckOnly
.EXAMPLE
    .\scripts\build-cef.ps1
#>
param(
    # CEF release branch: the Chromium build number (8195 = Chromium 160)
    [string]$Branch = '8195',
    # short path without spaces, on an NTFS drive
    [string]$Root = 'D:\cef',
    # only check this PC
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
function Assert-Native([string]$What) { if ($LASTEXITCODE -ne 0) { throw "$What failed ($LASTEXITCODE)" } }

# --- this PC ---------------------------------------------------------------
$problems = @()
if ($Root -match '\s' -or $Root.Length -gt 20) { $problems += "Root '$Root' must be short and without spaces." }
$drive = Get-PSDrive -Name ($Root.Substring(0, 1))
$free = [math]::Round($drive.Free / 1GB)
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
$cpu = [Environment]::ProcessorCount
Write-Host "Free on $($drive.Name): $free GB, RAM: $ram GB, logical processors: $cpu"
if ($free -lt 200 -and -not (Test-Path (Join-Path $Root 'chromium_git'))) { $problems += "Less than 200 GB free on drive $($drive.Name):." }
if ($ram -lt 31) { $problems += 'Less than 32 GB RAM: linking Chromium is likely to fail.' }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { $problems += 'Git is missing.' }

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = $null
if (Test-Path $vswhere) {
    $vs = & $vswhere -products * -version '[18.0,19.0)' -latest -requires Microsoft.VisualStudio.Component.VC.ATLMFC -property installationPath
}
if (-not $vs) { $problems += 'Visual Studio 2026 with "Desktop development with C++" and "C++ ATL/MFC" is missing.' }

$kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10'
if (-not (Test-Path (Join-Path $kits 'Include\10.0.28000.0'))) { $problems += 'Windows 11 SDK 10.0.28000 is missing.' }
if (-not (Test-Path (Join-Path $kits 'Debuggers\x64\dbghelp.dll'))) { $problems += '"Debugging Tools for Windows" (part of the SDK) are missing.' }

if ($problems) {
    $problems | ForEach-Object { Write-Host "MISSING: $_" -ForegroundColor Yellow }
    throw "$($problems.Count) requirement(s) not met."
}
Write-Host 'This PC meets the requirements.' -ForegroundColor Green
if ($CheckOnly) { return }

# --- tools -----------------------------------------------------------------
$depot = Join-Path $Root 'depot_tools'
$src = Join-Path $Root 'chromium_git'
$automate = Join-Path $Root 'automate'
New-Item -ItemType Directory -Force -Path $src, $automate | Out-Null

if (-not (Test-Path $depot)) {
    & git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git $depot
    Assert-Native 'clone of depot_tools'
}
$script = Join-Path $automate 'automate-git.py'
& curl.exe -fsSL -o $script https://raw.githubusercontent.com/chromiumembedded/cef/master/tools/automate/automate-git.py
Assert-Native 'download of automate-git.py'

$env:Path = "$depot;$env:Path"
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = '0'     # use the installed Visual Studio
$env:GYP_MSVS_VERSION = '2026'
$env:vs2026_install = $vs
$env:GN_DEFINES = 'is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome'
$env:CEF_ARCHIVE_FORMAT = 'tar.bz2'
& git config --global core.longpaths true; Assert-Native 'git config'

# the first call fetches depot_tools' own Python and Git
& (Join-Path $depot 'gclient.bat') --version
Assert-Native 'setup of depot_tools'

# --- build -----------------------------------------------------------------
$start = Get-Date
Push-Location $src
try {
    & (Join-Path $depot 'python3.bat') $script `
        "--download-dir=$src" "--depot-tools-dir=$depot" "--branch=$Branch" `
        --x64-build --no-debug-build --no-debug-tests --no-release-tests `
        --with-pgo-profiles --no-chromium-history --distrib-subdir=cef_aurora --force-build
    Assert-Native 'build of CEF'
} finally { Pop-Location }

$distrib = Join-Path $src 'chromium\src\cef\binary_distrib'
Write-Host ("Done after {0:N1} hours. Packages in {1}:" -f ((Get-Date) - $start).TotalHours, $distrib) -ForegroundColor Green
Get-ChildItem $distrib | ForEach-Object { Write-Host "  $($_.Name)" }
$dll = Get-ChildItem $distrib -Recurse -Filter libcef.dll | Select-Object -First 1
if ($dll) { Write-Host "libcef.dll version: $($dll.VersionInfo.ProductVersion)" }
