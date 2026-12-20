#requires -Version 7
<#
.SYNOPSIS
  Netwatch: locks down and manages a child's Windows account, at a level a parent chooses, from
  any of the parent's devices on the tailnet. See README.md; what it does and does not do is in
  POLICY.md.

.EXAMPLE
  ./netwatch.ps1 status                 # the level, today's screen time, the child's session
  ./netwatch.ps1 levels                 # every level and what it allows
  ./netwatch.ps1 plan [<level>]         # what a level means for this computer (the one in force by default); changes nothing
  ./netwatch.ps1 tick [-DryRun]         # hold the level in place, count time, warn, sign out (the scheduler runs it each minute)
  ./netwatch.ps1 level <name> [<until>] # set the level: until 90m, 2h, 21:00, tomorrow; "default" goes back to the default
  ./netwatch.ps1 extend <minutes>       # more time today, also outside the level's hours
  ./netwatch.ps1 signout                # sign the child out now
  ./netwatch.ps1 serve                  # the control page, on this computer's Tailscale address (the scheduler runs it at startup)
  ./netwatch.ps1 validate               # check config.local.json and the levels; exits 1 on a problem
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][ValidateSet('status', 'levels', 'plan', 'tick', 'level', 'extend', 'signout', 'serve', 'validate')][string]$Command = 'status',
    [Parameter(Position = 1)][string]$Arg,
    [Parameter(Position = 2)][string]$Arg2,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$Root      = $PSScriptRoot
$StateDir  = Join-Path $Root 'state'
$LogsDir   = Join-Path $Root 'logs'
$LevelsDir = Join-Path $Root 'levels'
foreach ($d in $StateDir, $LogsDir) { New-Item -ItemType Directory -Force $d | Out-Null }
foreach ($f in Get-ChildItem (Join-Path $Root 'lib') -Filter *.ps1) { . $f.FullName }

$Config = Get-NetwatchConfig
$Me = "$([Environment]::UserName) at this computer"

function Assert-Admin {
    if (-not (Test-NetwatchAdmin)) { throw "'$Command' changes the computer: run it from an elevated PowerShell (or let the scheduled task run it as SYSTEM)." }
}

switch ($Command) {
    'status' {
        $levels = Get-NetwatchLevels
        $level = Get-NetwatchActiveLevel $Config $levels
        $choice = Get-NetwatchLevelChoice
        $usage = Get-NetwatchUsage
        $left = Get-NetwatchMinutesLeft $level $usage
        $status = Read-NetwatchJson (Join-Path $StateDir 'status.json') @{}
        "Level      $($level.name)$($choice ? ($choice.until ? " until $(([datetime]$choice.until).ToString('ddd HH:mm')), set by $($choice.by)" : " until changed, set by $($choice.by)") : ' (default)')"
        "Today      $($usage.used) min used, $(($left -eq [int]::MaxValue) ? 'no limit' : "$left min left")$($usage.bonus ? " ($($usage.bonus) extra)" : '')"
        "Child      $($Config.child.account ? "$($Config.child.account): $($status.session ?? 'not seen yet')" : 'not set (child.account in config.local.json)')"
        "Last tick  $($status.at ? ([datetime]$status.at).ToString('yyyy-MM-dd HH:mm:ss') : 'never')"
        "Control    $($Config.server.address ? "http://$($Config.server.address):$($Config.server.port)/" : 'not set up (server.address in config.local.json)')"
    }
    'levels' {
        foreach ($l in (Get-NetwatchLevels).Values) {
            $today = Get-NetwatchDayValue $l.hours (Get-Date)
            $min = Get-NetwatchDailyMinutes $l
            $when = ($null -eq $today) ? 'any time' : (@($today).Count ? (@($today) -join ', ') : 'not at all')
            '{0,-10} {1}' -f $l.name, $l.description
            '{0,-10} today: {1}; {2}' -f '', $when, (($null -eq $min) ? 'no daily limit' : "$min min")
        }
    }
    'plan' {
        $levels = Get-NetwatchLevels
        $level = $Arg ? $levels[$Arg] : (Get-NetwatchActiveLevel $Config $levels)
        if (-not $level) { throw "There is no level '$Arg'." }
        $plan = New-NetwatchPlan $level $Config
        "Level $($plan.level), with the baseline: $(@($Config.baseline) -join ', ')"
        foreach ($v in $plan.registry) { '  {0,-7} {1}\{2} = {3}' -f $v.scope, $v.path, $v.name, $v.value }
        "  stops:   $($plan.apps ? ($plan.apps -join ', ') : 'nothing')"
        "  blocks:  $($plan.sites ? ($plan.sites -join ', ') : 'no sites')"
        "  dns:     $($plan.dns ? ($plan.dns -join ', ') : 'as Windows has it')"
    }
    'tick' {
        if (-not $DryRun) { Assert-Admin }
        $script:Quiet = -not $DryRun -and -not [Environment]::UserInteractive
        $r = Invoke-NetwatchLocked { Invoke-NetwatchTick $Config -DryRun:$DryRun }
        if ($DryRun) {
            "Level $($r.level): $($r.used) min used, $(($r.left -eq [int]::MaxValue) ? 'no limit' : "$($r.left) min left")"
            foreach ($c in $r.changes) { "  would: $c" }
            if ($r.action) { "  would have: $($r.action)" }
        }
    }
    'level' {
        Assert-Admin
        if (-not $Arg) { throw 'Name a level (./netwatch.ps1 levels lists them), or "default".' }
        Invoke-NetwatchLocked { Set-NetwatchLevelChoice $Arg (ConvertTo-NetwatchUntil $Arg2) $Me (Get-NetwatchLevels); $null = Invoke-NetwatchTick $Config }
    }
    'extend' {
        Assert-Admin
        if ($Arg -notmatch '^\d+$') { throw 'Give the minutes: ./netwatch.ps1 extend 30' }
        Invoke-NetwatchLocked { Add-NetwatchExtension ([int]$Arg) $Me; $null = Invoke-NetwatchTick $Config }
    }
    'signout' {
        Assert-Admin
        $s = Get-NetwatchChildSession $Config.child.account
        if (-not $s) { 'The child is not signed in.'; break }
        Add-NetwatchAudit $Me 'sign out' "session $($s.id)"
        Invoke-NetwatchSignOut $s.id
    }
    'serve' {
        Assert-Admin
        Start-NetwatchServer $Config
    }
    'validate' {
        $problems = @(Test-NetwatchLevels (Get-NetwatchLevels))
        if (-not $Config.child.account) { $problems += 'config: child.account is not set' }
        elseif ($IsWindows -and -not (Get-NetwatchChildSid $Config.child.account)) { $problems += "config: there is no account '$($Config.child.account)' on this computer" }
        foreach ($p in @($Config.baseline)) { if ($p -notin (Get-NetwatchPolicyNames)) { $problems += "config: baseline names no policy called '$p'" } }
        if (-not (Get-NetwatchLevels).Contains($Config.defaultLevel)) { $problems += "config: defaultLevel '$($Config.defaultLevel)' is not a level" }
        if (-not @($Config.parents.devices).Count -and -not @($Config.parents.logins).Count) { $problems += 'config: no parent device or login is named, so the control page lets nobody in' }
        if ($problems) { $problems | ForEach-Object { "PROBLEM  $_" }; exit 1 }
        'Config and levels are fine.'
    }
}
