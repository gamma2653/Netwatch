# config.local.json: what this computer's Netwatch is set to. It is machine-local and never
# committed (config.example.json is the template). Settings, with their defaults:
#
#   child.account      the Windows account Netwatch manages (a standard user, never an admin)
#   defaultLevel       the level in force when no parent has chosen one ("young")
#   baseline           policies every level gets, whatever it says: the tamper floor (see POLICY.md)
#   warnMinutes        when the child is warned before being signed out ([5, 1])
#   server.address     this computer's Tailscale address; the control page is served there only
#   server.port        (2590)
#   parents.devices    tailnet device names that may use the control page
#   parents.logins     tailnet logins that may use it, from any of their devices
#   update             where and how often Netwatch updates itself (lib/Update.ps1)
#
# A parent device or login must be named: with neither, the control page lets nobody in.

$NetwatchDefaults = @{
    child        = @{ account = '' }
    defaultLevel = 'young'
    baseline     = @('no-registry-editor', 'no-private-browsing', 'no-browser-guest', 'browser-doh-off', 'tailscale-unattended')
    warnMinutes  = @(5, 1)
    server       = @{ address = ''; port = 2590 }
    parents      = @{ devices = @(); logins = @() }
    update       = @{ enabled = $true; repo = 'gamma2653/Netwatch'; branch = 'main'; token = ''; everyMinutes = 15 }
}

function Merge-NetwatchTable($Base, $Over) {
    # $Base with $Over laid on top, table by table. Lists and values in $Over replace $Base's.
    $out = @{}
    foreach ($k in $Base.Keys) { $out[$k] = $Base[$k] }
    if ($Over -is [System.Collections.IDictionary]) {
        foreach ($k in $Over.Keys) {
            $out[$k] = ($out[$k] -is [System.Collections.IDictionary] -and $Over[$k] -is [System.Collections.IDictionary]) `
                ? (Merge-NetwatchTable $out[$k] $Over[$k]) : $Over[$k]
        }
    }
    $out
}

function Get-NetwatchConfig([string]$Path = (Join-Path $Root 'config.local.json')) {
    Merge-NetwatchTable $NetwatchDefaults (Read-NetwatchJson $Path @{})
}
