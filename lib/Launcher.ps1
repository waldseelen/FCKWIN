$ErrorActionPreference = 'Stop'
$options = @{}
for ($i=0; $i -lt $args.Count; $i++) {
    $token = [string]$args[$i]
    $names = 'Audit','DryRun','Apply','Undo','Forget','History','PauseWatchdog','RemoveWatchdog','Module','Action','Package','Profile','Menu','Adopt','Guard','InstallGuard','RemoveGuard'
    # Ordinal comparison: tr-TR culture folds 'I' to dotless 'ı', so -match would reject -AUDIT.
    $key = $null
    if ($token -cmatch '^--?([A-Za-z]+)$') { $key = $names | Where-Object { [string]::Equals($_, $Matches[1], 'OrdinalIgnoreCase') } }
    if (!$key) {
        Write-Warning "Unknown option: $token"
        exit 2
    }
    if ($options.ContainsKey($key)) { exit 2 }
    if ($key -in 'Module','Action','Package','Profile','Guard') {
        $i++
        if ($i -ge $args.Count -or $args[$i] -cnotmatch '^[A-Za-z0-9_.-]+$' -or $args[$i] -like '-*') { exit 2 }
        $options[$key] = $args[$i]
    } else { $options[$key] = $true }
}
& (Join-Path (Split-Path $PSScriptRoot) 'fckwin.ps1') @options
exit $LASTEXITCODE
