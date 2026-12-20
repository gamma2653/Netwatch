# Safe writes of Netwatch's state files (as HERA's lib/AtomicWrite.ps1). The text is written
# beside the file and moved over it in one step, so a write cut off part way (power loss, a
# killed tick) leaves the previous file whole. The web server and the tick are two processes
# that save some of the same files, so each save has a temporary file of its own.

function Write-NetwatchFileAtomic {
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][string]$Value
    )
    $Path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $tmp = '{0}.{1}-{2}.tmp' -f $Path, $PID, [guid]::NewGuid().ToString('n').Substring(0, 8)
    try {
        Set-Content -LiteralPath $tmp -Value $Value -Encoding utf8NoBOM
        for ($try = 1; ; $try++) {
            # A reader in the other process can hold the file for a moment.
            try { [System.IO.File]::Move($tmp, $Path, $true); break }
            catch { if ($try -ge 5) { throw }; Start-Sleep -Milliseconds 100 }
        }
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw
    }
}

function Read-NetwatchJson([string]$Path, $Default = $null) {
    # The file as a hashtable, or $Default when it is missing, empty or not JSON. A state file
    # that cannot be read is treated as absent, never as a reason to stop enforcing.
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $Default }
    try {
        $text = Get-Content -LiteralPath $Path -Raw
        if (-not $text -or -not $text.Trim()) { return $Default }
        $text | ConvertFrom-Json -AsHashtable
    } catch { $Default }
}

function Save-NetwatchJson([string]$Path, $Value) {
    Write-NetwatchFileAtomic $Path ($Value | ConvertTo-Json -Depth 8)
}
