# Night City Menu - test
# 1. compiles every Lua file in src\ with LuaJIT (the engine CET uses)
# 2. stages src\ in the game's folder layout and runs it through the loader in a mock CET:
#    every page, every button, every toggle and hotkey, plus hot reload of a good build,
#    a broken build (old one must survive) and the recovery.
# Exit code 0 = pass.
param([switch]$Quiet)

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$src = Join-Path $root "src"
$luajit = Join-Path $env:LOCALAPPDATA "Programs\LuaJIT\bin\luajit.exe"
if (-not (Test-Path $luajit)) { Write-Host "LuaJIT not found at $luajit (winget install DEVCOM.LuaJIT)" -ForegroundColor Red; exit 2 }

# 1. compile
$bad = 0
Get-ChildItem $src -Recurse -Filter *.lua | ForEach-Object {
    $out = & $luajit -e "local f,e=loadfile([[$($_.FullName)]]) if not f then print(e) os.exit(1) end"
    if ($LASTEXITCODE -ne 0) { Write-Host "COMPILE FAIL $out" -ForegroundColor Red; $bad++ }
}
if ($bad -gt 0) { exit 1 }
if (-not $Quiet) { Write-Host "Compile: all files OK" -ForegroundColor Green }

# 2. stage + run
$stage = Join-Path $env:TEMP "ncm-test-stage"
Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force (Join-Path $stage "app") | Out-Null
Copy-Item (Join-Path $src "loader\init.lua") (Join-Path $stage "init.lua")
Copy-Item -Recurse (Join-Path $src "app\*") (Join-Path $stage "app")
Set-Content -Path (Join-Path $stage "app\build.json") -Value '{"build":1,"time":"test"}' -Encoding ascii

Push-Location $stage
try {
    $output = & $luajit (Join-Path $PSScriptRoot "mockcet.lua") . 2>&1
    $code = $LASTEXITCODE
} finally { Pop-Location }

if ($code -eq 0) {
    if (-not $Quiet) { $output | ForEach-Object { Write-Host "  $_" } }
    Write-Host "Mock run: PASS" -ForegroundColor Green
} else {
    $output | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
    Write-Host "Mock run: FAIL" -ForegroundColor Red
}
exit $code
