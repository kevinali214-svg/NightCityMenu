# Night City Menu - watch
# Leave this running while you work: every time a file in src\ is saved, it tests and deploys.
# With the game open, the menu hot-reloads about a second later. Ctrl+C to stop.

$root = Split-Path $PSScriptRoot -Parent
$src = Join-Path $root "src"
$deploy = Join-Path $PSScriptRoot "deploy.ps1"

$watcher = New-Object IO.FileSystemWatcher $src, "*.*"
$watcher.IncludeSubdirectories = $true
$watcher.NotifyFilter = [IO.NotifyFilters]"LastWrite, FileName, DirectoryName"
$watcher.EnableRaisingEvents = $true
$events = @(
    Register-ObjectEvent $watcher Changed -SourceIdentifier ncm.changed
    Register-ObjectEvent $watcher Created -SourceIdentifier ncm.created
    Register-ObjectEvent $watcher Deleted -SourceIdentifier ncm.deleted
    Register-ObjectEvent $watcher Renamed -SourceIdentifier ncm.renamed
)

Write-Host "Watching $src  (Ctrl+C to stop)" -ForegroundColor Cyan
& powershell -NoProfile -ExecutionPolicy Bypass -File $deploy

try {
    while ($true) {
        $e = Wait-Event -Timeout 1
        if (-not $e) { continue }
        # Debounce: editors save in bursts; wait until things are quiet for 600 ms.
        do {
            Get-Event | Remove-Event
            Start-Sleep -Milliseconds 600
        } while (Get-Event)
        & powershell -NoProfile -ExecutionPolicy Bypass -File $deploy
    }
} finally {
    $events | ForEach-Object { Unregister-Event -SourceIdentifier $_.Name -ErrorAction SilentlyContinue }
    $watcher.Dispose()
}
