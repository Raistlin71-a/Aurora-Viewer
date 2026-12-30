<#
.SYNOPSIS
    Builds the media plugins against the own CEF (scripts\build-cef.ps1),
    as the Windows job of the "Media plugins" workflow does with Linden Lab's.

.EXAMPLE
    .\scripts\build-media-local.ps1 -CheckOnly
.EXAMPLE
    .\scripts\build-media-local.ps1
#>
param(
    [string]$Cef = 'D:\cef\chromium_git\chromium\src\cef\binary_distrib\cef_aurora',
    # short path without spaces
    [string]$Work = 'D:\mp',
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
function Assert-Native([string]$What) { if ($LASTEXITCODE -ne 0) { throw "$What failed ($LASTEXITCODE)" } }

# the same pins as .github/workflows/media-plugins.yml
$firestormSha = 'c33bfee253160cceefdb7c98d864fbb736e8ed9a'
$variablesSha = 'c17312d38377c003977cf5b6dcc83c6042eba194'
$dullahanSha = '7ea86f8c91a13f567aa1d6948ec8500f28c94c45'
$repo = Split-Path -Parent $PSScriptRoot

# --- requirements ----------------------------------------------------------
$problems = @()
if (-not (Test-Path (Join-Path $Cef 'Release\libcef.dll'))) { $problems += "No CEF build in $Cef (run scripts\build-cef.ps1)." }
foreach ($tool in 'git', 'cmake', 'py') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { $problems += "$tool is not in PATH." }
}
if (Get-Command py -ErrorAction SilentlyContinue) {
    if (-not (& py --list | Select-String '3\.11')) { $problems += 'Python 3.11 is missing.' }
}
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs2022 = & $vswhere -products * -version '[17.0,18.0)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs2022) { $problems += 'Visual Studio 2022 (or its Build Tools) with the C++ tools is missing.' }
$bash = Join-Path $env:ProgramFiles 'Git\bin\bash.exe'
if (-not (Test-Path $bash)) { $problems += "Git Bash is missing: $bash" }
if ($problems) {
    $problems | ForEach-Object { Write-Host "MISSING: $_" -ForegroundColor Yellow }
    throw "$($problems.Count) requirement(s) not met."
}
Write-Host 'All requirements are met.' -ForegroundColor Green
if ($CheckOnly) { return }

New-Item -ItemType Directory -Force -Path $Work | Out-Null
function Get-Source([string]$Dir, [string]$Url, [string]$Sha) {
    if (Test-Path (Join-Path $Dir '.complete')) { return }
    if (Test-Path $Dir) { Remove-Item -Recurse -Force $Dir }
    & git -c core.autocrlf=false init -q $Dir; Assert-Native 'git init'
    & git -C $Dir config core.autocrlf false; Assert-Native 'git config'
    & git -C $Dir config core.longpaths true; Assert-Native 'git config'
    & git -C $Dir remote add origin $Url; Assert-Native 'git remote'
    & git -C $Dir fetch -q --depth 1 origin $Sha; Assert-Native 'git fetch'
    & git -C $Dir checkout -q $Sha; Assert-Native 'git checkout'
    New-Item -ItemType File -Path (Join-Path $Dir '.complete') | Out-Null
}
# the patches with LF endings, whatever this checkout uses
function Install-Patch([string]$Dir, [string]$Name) {
    $marker = Join-Path $Dir '.patched'
    if (Test-Path $marker) { return }
    $text = [IO.File]::ReadAllText((Join-Path $repo "packaging\media-plugins\$Name")).Replace("`r`n", "`n")
    $copy = Join-Path $Work $Name
    [IO.File]::WriteAllText($copy, $text, [Text.UTF8Encoding]::new($false))
    & git -C $Dir apply --index $copy; Assert-Native "git apply $Name"
    New-Item -ItemType File -Path $marker | Out-Null
}

# --- Firestorm sources and prebuilt packages --------------------------------
$fs = Join-Path $Work 'fs'
$vars = Join-Path $Work 'fs-vars'
Get-Source $fs 'https://github.com/FirestormViewer/phoenix-firestorm' $firestormSha
Get-Source $vars 'https://github.com/FirestormViewer/fs-build-variables' $variablesSha
Install-Patch $fs 'firestorm-windows.patch'

$venv = Join-Path $Work 'venv'
if (-not (Test-Path (Join-Path $venv 'Scripts\python.exe'))) { & py -3.11 -m venv $venv; Assert-Native 'venv' }
$env:Path = "$(Join-Path $venv 'Scripts');$env:Path"
& python -m pip install -q -r (Join-Path $fs 'requirements.txt'); Assert-Native 'pip install'
$env:AUTOBUILD_VSVER = '170'
$env:AUTOBUILD_VARIABLES_FILE = Join-Path $vars 'variables'
Push-Location $fs
try { & $bash -c 'autobuild configure -c ReleaseFS_open -A 64'; Assert-Native 'autobuild configure' } finally { Pop-Location }
$build = Join-Path $fs 'build-vc170-64'
$packages = Join-Path $build 'packages'

# --- the wrapper library of the own CEF --------------------------------------
$wrapper = Join-Path $Work 'wrapper'
& cmake -S $Cef -B $wrapper -G 'Visual Studio 17 2022' -A x64 -DCEF_RUNTIME_LIBRARY_FLAG=/MD -DUSE_SANDBOX=OFF
Assert-Native 'cmake (wrapper)'
& cmake --build $wrapper --config Release --target libcef_dll_wrapper --parallel
Assert-Native 'build of libcef_dll_wrapper'

# --- Dullahan ----------------------------------------------------------------
$dullahan = Join-Path $Work 'dullahan'
Get-Source $dullahan 'https://github.com/secondlife/dullahan' $dullahanSha
Install-Patch $dullahan 'dullahan-windows.patch'
$out = Join-Path $Work 'dullahan-out'
& cmake -S $dullahan -B $out -G 'Visual Studio 17 2022' -A x64 "-DCEF_WRAPPER_DIR=$($Cef.Replace('\', '/'))" "-DCEF_WRAPPER_BUILD_DIR=$($wrapper.Replace('\', '/'))"
Assert-Native 'cmake (Dullahan)'
& cmake --build $out --config Release --target dullahan --parallel
Assert-Native 'build of Dullahan'

# --- own CEF in place of the prebuilt one ------------------------------------
$lib = Join-Path $packages 'lib\release'
Copy-Item -Force (Join-Path $Cef 'Release\libcef.lib') $lib
Copy-Item -Force (Join-Path $wrapper 'libcef_dll_wrapper\Release\libcef_dll_wrapper.lib') $lib
Copy-Item -Force (Join-Path $out 'Release\dullahan.lib') $lib
foreach ($header in 'dullahan.h', 'dullahan_version.h') {
    Copy-Item -Force (Join-Path $dullahan "src\$header") (Join-Path $packages 'include\cef')
}
# remove the old CEF files first, so that none of them ends up in the pack
$bin = Join-Path $packages 'bin\release'
foreach ($old in 'libEGL.dll', 'libGLESv2.dll', 'dxil.dll') {
    $path = Join-Path $bin $old
    if (Test-Path $path) { Remove-Item -Force $path }
}
Copy-Item -Force -Recurse (Join-Path $Cef 'Release\*') $bin
Copy-Item -Force -Recurse (Join-Path $Cef 'Resources\*') (Join-Path $packages 'resources')
Copy-Item -Force (Join-Path $Cef 'LICENSE.txt') (Join-Path $packages 'LICENSES\cef.txt')

# --- launcher, plugin, pack --------------------------------------------------
& cmake --build $build --config Release --parallel --target SLPlugin media_plugin_cef
Assert-Native 'build of the plugin'
$pack = Join-Path $Work 'pack'
if (Test-Path $pack) { Remove-Item -Recurse -Force $pack }
& (Join-Path $PSScriptRoot 'package-media-plugins.ps1') -Source $fs -Build $build -Out $pack -Version 'local-cef160'
Write-Host "Done. In the viewer, set the plugins folder to: $pack" -ForegroundColor Green
