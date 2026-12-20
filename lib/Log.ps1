# Two records. logs/netwatch-<date>.log is what Netwatch did, for whoever is looking into it.
# state/audit.jsonl is what a parent changed (level, extra time, sign-out), one JSON line each,
# shown on the control page: the child's own changes cannot appear there, because the child
# cannot make any.

function Write-Log([string]$Message, [string]$Level = 'info') {
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    if ($script:LogsDir) {
        try {
            New-Item -ItemType Directory -Force $script:LogsDir | Out-Null
            Add-Content -LiteralPath (Join-Path $script:LogsDir ('netwatch-{0}.log' -f (Get-Date -Format 'yyyy-MM-dd'))) -Value $line
        } catch { }
    }
    if (-not $script:Quiet) { Write-Host $line }
}

function Add-NetwatchAudit([string]$Who, [string]$Action, [string]$Detail = '', [datetime]$Now = (Get-Date)) {
    $entry = [ordered]@{ at = $Now.ToString('o'); who = $Who; action = $Action; detail = $Detail } | ConvertTo-Json -Compress
    Add-Content -LiteralPath (Join-Path $script:StateDir 'audit.jsonl') -Value $entry
    Write-Log "$Who`: $Action $Detail"
}

function Get-NetwatchAudit([int]$Last = 20) {
    $file = Join-Path $script:StateDir 'audit.jsonl'
    if (-not (Test-Path -LiteralPath $file)) { return @() }
    @(Get-Content -LiteralPath $file -Tail $Last | ForEach-Object {
        try { $_ | ConvertFrom-Json -AsHashtable } catch { }
    })
}
