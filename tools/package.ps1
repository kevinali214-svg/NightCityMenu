# Night City Menu - package a release
# Runs the tests, then builds dist\NightCityMenu-<version>.zip laid out the way mod managers and a
# manual install expect: unpack into the game folder and the files land in
#   bin\x64\plugins\cyber_engine_tweaks\mods\NightCityMenu\
# The zip never contains a config, logs or anything from the developer's game folder.
#   -SkipTests   package without running the tests (not recommended)
param([switch]$SkipTests)

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$src = Join-Path $root "src"

if (-not $SkipTests) {
    & (Join-Path $PSScriptRoot "test.ps1") -Quiet
    if ($LASTEXITCODE -ne 0) { Write-Host "NOT packaged: tests failed." -ForegroundColor Red; exit 1 }
}

$core = Get-Content (Join-Path $src "app\modules\core.lua") -Raw
if ($core -notmatch 'version\s*=\s*"([0-9][0-9A-Za-z\.\-]*)"') { Write-Host "Version not found in core.lua" -ForegroundColor Red; exit 1 }
$version = $Matches[1]

$dist = Join-Path $root "dist"
$stage = Join-Path $dist "stage"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
$mod = Join-Path $stage "bin\x64\plugins\cyber_engine_tweaks\mods\NightCityMenu"
New-Item -ItemType Directory -Force (Join-Path $mod "app") | Out-Null

Copy-Item (Join-Path $src "loader\init.lua") (Join-Path $mod "init.lua")
robocopy (Join-Path $src "app") (Join-Path $mod "app") /E /XF build.json README.md /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { Write-Host "Copy failed (robocopy $LASTEXITCODE)" -ForegroundColor Red; exit 1 }
Copy-Item (Join-Path $src "app\README.md") (Join-Path $mod "README.md")
Copy-Item (Join-Path $root "LICENSE") (Join-Path $mod "LICENSE")   # MIT: the notice travels with every copy
$reds = Join-Path $stage "r6\scripts\NightCityMenu"
New-Item -ItemType Directory -Force $reds | Out-Null
Copy-Item (Join-Path $src "redscript\NightCityMenu.reds") (Join-Path $reds "NightCityMenu.reds")

# A release build: the loader does not watch for new builds and the menu hides its developer section.
$commit = ""
try { $commit = (git -C $root rev-parse --short HEAD 2>$null) } catch {}
$info = [ordered]@{ build = $version; time = (Get-Date -Format "yyyy-MM-dd"); commit = "$commit"; notes = ""; release = $true }
[IO.File]::WriteAllText((Join-Path $mod "app\build.json"), ($info | ConvertTo-Json -Compress))

# Nothing personal or machine-specific may ship.
$bad = Get-ChildItem $stage -Recurse -File | Where-Object { $_.Name -match '^(config\.json|graphics_options\.json|db\.sqlite3)$' -or $_.Extension -eq ".log" }
if ($bad) { Write-Host "Refusing to package: $($bad.FullName -join ', ')" -ForegroundColor Red; exit 1 }

$zip = Join-Path $dist "NightCityMenu-$version.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $stage "bin"), (Join-Path $stage "r6") -DestinationPath $zip
Remove-Item -Recurse -Force $stage

$size = [math]::Round((Get-Item $zip).Length / 1KB)
Write-Host "Packaged $zip ($size KB)" -ForegroundColor Green
exit 0
