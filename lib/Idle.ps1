# Idle mode: Netwatch stays installed and reachable, and lifts every restriction. While it is
# idle, the tick takes away every policy, the hosts block and the DNS it set (the baseline too),
# counts no screen time, warns no one and signs no one out. The level stays as it was chosen, and
# applies again the moment idle mode ends: when a parent resumes, or at the time they gave.
#
# The one thing idle mode keeps is what lets a parent end it: Tailscale staying connected while
# nobody is signed in ($NetwatchKeepAlive). Updates go on as well (lib/Update.ps1).
#
# state/idle.json: { until: <time or null>, by, at }.

$NetwatchKeepAlive = @('tailscale-unattended')

function Get-NetwatchIdle([datetime]$Now = (Get-Date)) {
    # Idle mode as it stands: @{ until; by; at }, or $null when it is off or its time has passed.
    $i = Read-NetwatchJson (Join-Path $script:StateDir 'idle.json')
    if (-not $i -or -not $i.at) { return $null }
    if ($i.until) {
        $until = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$i.until, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$until)) { return $null }
        if ($until.Kind -eq 'Utc') { $until = $until.ToLocalTime() }
        if ($until -le $Now) { return $null }
    }
    $i
}

function Set-NetwatchIdle($Until, [string]$By, [datetime]$Now = (Get-Date)) {
    # Idle until $Until ($null: until resumed).
    Save-NetwatchJson (Join-Path $script:StateDir 'idle.json') @{ until = ($Until ? ([datetime]$Until).ToString('o') : $null); by = $By; at = $Now.ToString('o') }
    Add-NetwatchAudit $By 'idle' ($Until ? "until $(([datetime]$Until).ToString('ddd HH:mm'))" : 'until resumed') $Now
}

function Clear-NetwatchIdle([string]$By, [datetime]$Now = (Get-Date)) {
    $file = Join-Path $script:StateDir 'idle.json'
    $was = Test-Path -LiteralPath $file
    Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    Add-NetwatchAudit $By 'resume' ($was ? 'restrictions back on' : 'was not idle') $Now
}

function New-NetwatchIdlePlan($Config) {
    # The plan while idle: the keep-alive policies only, nothing blocked, DNS as Windows has it.
    # Only those the baseline holds too: idle mode never adds a policy that was not there.
    $keep = @{ name = 'idle'; policies = @() }
    $plan = New-NetwatchPlan $keep (@{ baseline = @($NetwatchKeepAlive | Where-Object { $_ -in @($Config.baseline) }) })
    $plan.level = 'idle'
    $plan
}
