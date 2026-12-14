# Night City Menu - test
# 1. compiles every Lua file in src\ with LuaJIT (the engine CET uses)
# 2. stages src\ in the game's folder layout and runs it through the loader in a mock CET, once per
#    environment profile: normal, stripped-down, tiny window, random API failures, and a stress run.
#    -Only <profile> runs just one of them (full, bare, narrow, chaos, stress).
# Exit code 0 = pass.
param([switch]$Quiet, [string]$Only = "")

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

# 2. stage + run, once per environment profile (see the top of mockcet.lua)
#    full    every page, button, toggle and hotkey, spawner / NPC control / console scenarios, hot reload
#    bare    no Codeware, older ImGui without draw lists, no debug library
#    narrow  tiny window, small screen
#    chaos   game API calls fail at random (several seeds): nothing may escape, ImGui must stay balanced
#    release the full run again on a build stamped as a packaged release (no watching for new builds)
#    stress  20,000-record databases, thousands of frames clicking everything, spawn spam, timing + memory
$runs = @(
    @{ profile = "full" }, @{ profile = "bare" }, @{ profile = "narrow" },
    @{ profile = "chaos"; seed = 1 }, @{ profile = "chaos"; seed = 2 }, @{ profile = "chaos"; seed = 3 },
    @{ profile = "chaos"; seed = 4 }, @{ profile = "chaos"; seed = 5 },
    @{ profile = "stress" },
    @{ profile = "full"; release = $true }
)
if ($Only) { $runs = $runs | Where-Object { $_.profile -eq $Only } }

$failed = 0
foreach ($run in $runs) {
    $name = $(if ($run.release) { "release" } else { $run.profile }) + $(if ($run.seed) { " #" + $run.seed } else { "" })
    # One folder per test process: the watcher and a manual run may test at the same time.
    $stage = Join-Path $env:TEMP "ncm-test-stage-$PID"
    Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force (Join-Path $stage "app") | Out-Null
    Copy-Item (Join-Path $src "loader\init.lua") (Join-Path $stage "init.lua")
    Copy-Item -Recurse (Join-Path $src "app\*") (Join-Path $stage "app")
    $stamp = if ($run.release) { '{"build":"0.0.0","time":"test","release":true}' } else { '{"build":1,"time":"test"}' }
    Set-Content -Path (Join-Path $stage "app\build.json") -Value $stamp -Encoding ascii

    $env:NCM_PROFILE = $run.profile
    $env:NCM_SEED = "$($run.seed)"
    $env:NCM_RELEASE = $(if ($run.release) { "1" } else { "" })
    Push-Location $stage
    try {
        $output = & $luajit (Join-Path $PSScriptRoot "mockcet.lua") . 2>&1
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        Remove-Item Env:NCM_PROFILE, Env:NCM_SEED, Env:NCM_RELEASE -ErrorAction SilentlyContinue
        Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
    }

    if ($code -eq 0) {
        if (-not $Quiet) { $output | ForEach-Object { Write-Host "  $_" } }
        Write-Host "Mock run [$name]: PASS" -ForegroundColor Green
    } else {
        $output | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
        Write-Host "Mock run [$name]: FAIL" -ForegroundColor Red
        $failed++
    }
}

if ($failed -gt 0) { Write-Host "Mock run: FAIL ($failed of $($runs.Count) profiles)" -ForegroundColor Red; exit 1 }
Write-Host "Mock run: PASS ($($runs.Count) profiles)" -ForegroundColor Green
exit 0
