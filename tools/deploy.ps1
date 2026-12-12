# Night City Menu - deploy
# Tests src\, then copies it into the game. The running game picks the new build up within
# a second (the loader watches app\build.json, which is written last).
#   -SkipTests   deploy without running the tests (not recommended)
#   -Notes "..." text shown in the menu's Settings > Developer section
param([switch]$SkipTests, [string]$Notes = "")

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$src = Join-Path $root "src"
$game = if ($env:CYBERPUNK_PATH) { $env:CYBERPUNK_PATH } else { "C:\Program Files (x86)\Steam\steamapps\common\Cyberpunk 2077" }
$mod = Join-Path $game "bin\x64\plugins\cyber_engine_tweaks\mods\NightCityMenu"
$stamp = Get-Date -Format "HH:mm:ss"

if (-not $SkipTests) {
    & (Join-Path $PSScriptRoot "test.ps1") -Quiet
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[$stamp] NOT deployed: tests failed. The game keeps the last good build." -ForegroundColor Red
        exit 1
    }
}

New-Item -ItemType Directory -Force (Join-Path $mod "app") | Out-Null

# One-time migration from the old flat layout (before the loader existed).
$oldModules = Join-Path $mod "modules"
if (Test-Path $oldModules) { Remove-Item -Recurse -Force $oldModules }

# Loader: only copied when it changed (a loader change needs CET "Reload All Mods" once).
$loaderSrc = Join-Path $src "loader\init.lua"
$loaderDst = Join-Path $mod "init.lua"
$loaderChanged = -not (Test-Path $loaderDst) -or ((Get-FileHash $loaderSrc).Hash -ne (Get-FileHash $loaderDst).Hash)
if ($loaderChanged) { Copy-Item $loaderSrc $loaderDst -Force }

# App: mirror, but never touch the stamp (written below) - config.json lives outside app\.
robocopy (Join-Path $src "app") (Join-Path $mod "app") /MIR /XF build.json /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { Write-Host "[$stamp] Copy failed (robocopy $LASTEXITCODE)" -ForegroundColor Red; exit 1 }

# Build number + stamp (written last so the loader never sees a half-copied build).
$counter = Join-Path $root ".buildnumber"
$build = 1
if (Test-Path $counter) { $build = [int](Get-Content $counter) + 1 }
Set-Content $counter $build -Encoding ascii
$commit = ""
try { $commit = (git -C $root rev-parse --short HEAD 2>$null); if ((git -C $root status --porcelain 2>$null)) { $commit = "$commit+dirty" } } catch {}
$info = [ordered]@{ build = $build; time = (Get-Date -Format "yyyy-MM-dd HH:mm:ss"); commit = "$commit"; notes = $Notes }
$json = $info | ConvertTo-Json -Compress
[IO.File]::WriteAllText((Join-Path $mod "app\build.json"), $json)

Write-Host "[$stamp] Deployed build $build$(if ($commit) { " ($commit)" })" -ForegroundColor Green
if ($loaderChanged) {
    Write-Host "         Loader changed: if the game is running, press 'Reload All Mods' in CET once." -ForegroundColor Yellow
}
exit 0
