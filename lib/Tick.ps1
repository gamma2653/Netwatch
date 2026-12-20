# The tick, run every minute as SYSTEM (scripts/install.ps1): holds the level's plan in place,
# counts the child's screen time, warns them before their time ends and signs them out when it
# has. It also writes state/status.json, which the control page shows.
#
# Screen time is a minute counted on each tick that finds the child's session active and not on
# the lock screen; a minute is counted once however often the tick runs (state/usage.json keeps
# the last minute counted). The day's count starts again at midnight.
#
# A parent's "extend" gives minutes twice over: that many more minutes today, and leave to use
# them outside the level's hours until they have passed.

function Invoke-NetwatchLocked([scriptblock]$Do, [int]$TimeoutMs = 30000, [string]$Name = 'NetwatchState') {
    # Runs $Do holding the state lock, which the tick and the control page share: both read and
    # save state/usage.json, and without it a tick could save over a parent's extension.
    # Updates hold a lock of their own (lib/Update.ps1), so a slow download never holds up a tick.
    $m = [System.Threading.Mutex]::new($false, "Global\$Name")
    $held = $false
    try {
        try { $held = $m.WaitOne($TimeoutMs) } catch [System.Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'Another Netwatch process held the state lock for too long.' }
        & $Do
    } finally {
        if ($held) { $m.ReleaseMutex() }
        $m.Dispose()
    }
}

function Get-NetwatchUsage([datetime]$Now = (Get-Date)) {
    # Today's usage: @{ date; used; bonus; warned; counted; extendUntil }. A new day starts at nothing.
    $u = Read-NetwatchJson (Join-Path $script:StateDir 'usage.json') @{}
    $today = $Now.ToString('yyyy-MM-dd')
    if ($u.date -ne $today) { $u = @{ date = $today; used = 0; bonus = 0; warned = @(); counted = $null; extendUntil = $u.extendUntil } }
    foreach ($k in 'used', 'bonus') { $u[$k] = [int]($u[$k] ?? 0) }
    $u.warned = @($u.warned | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
    $u
}

function Save-NetwatchUsage($Usage) { Save-NetwatchJson (Join-Path $script:StateDir 'usage.json') $Usage }

function Add-NetwatchExtension([int]$Minutes, [string]$By, [datetime]$Now = (Get-Date)) {
    if ($Minutes -lt 1 -or $Minutes -gt 720) { throw 'Give from 1 to 720 minutes.' }
    $u = Get-NetwatchUsage $Now
    $u.bonus += $Minutes
    $from = $Now
    if ($u.extendUntil) { $t = [datetime]$u.extendUntil; if ($t -gt $Now) { $from = $t } }
    $u.extendUntil = $from.AddMinutes($Minutes).ToString('o')
    $u.warned = @()
    Save-NetwatchUsage $u
    Add-NetwatchAudit $By 'extend' "$Minutes minutes" $Now
}

function Get-NetwatchMinutesLeft($Level, $Usage, [datetime]$Now = (Get-Date)) {
    # Minutes the child has left now: the fewer of what the hours and the day's allowance leave.
    # [int]::MaxValue: no limit.
    $hours = Get-NetwatchHoursLeft $Level $Now
    if ($Usage.extendUntil) {
        $ext = [int][Math]::Ceiling((([datetime]$Usage.extendUntil) - $Now).TotalMinutes)
        if ($ext -gt $hours) { $hours = $ext }
    }
    $daily = Get-NetwatchDailyMinutes $Level $Now
    $budget = ($null -eq $daily) ? [int]::MaxValue : [Math]::Max(0, $daily + $Usage.bonus - $Usage.used)
    [Math]::Min($hours, $budget)
}

function Invoke-NetwatchTick($Config, [datetime]$Now = (Get-Date), [switch]$DryRun) {
    $levels = Get-NetwatchLevels
    $level = Get-NetwatchActiveLevel $Config $levels $Now
    # Idle mode (lib/Idle.ps1) lifts every restriction: the plan holds nothing but what keeps the
    # control page reachable, and no time is counted, warned about or ended.
    $idle = Get-NetwatchIdle $Now
    $plan = $idle ? (New-NetwatchIdlePlan $Config) : (New-NetwatchPlan $level $Config)
    $changes = @()
    try { $changes = Invoke-NetwatchPlan $plan $Config -DryRun:$DryRun }
    catch { Write-Log "Could not carry out the plan for '$($plan.level)': $_" 'error' }
    if (-not $DryRun) { foreach ($c in $changes) { Write-Log $c } }

    $usage = Get-NetwatchUsage $Now
    $session = Get-NetwatchChildSession $Config.child.account
    $minute = $Now.ToString('yyyy-MM-ddTHH:mm')
    if (-not $idle -and $session -and $session.state -eq 'Active' -and -not $session.locked -and $usage.counted -ne $minute) {
        $usage.used++; $usage.counted = $minute
    }
    $left = $idle ? [int]::MaxValue : (Get-NetwatchMinutesLeft $level $usage $Now)
    $action = $null
    if ($session -and -not $idle) {
        if (-not $DryRun) {
            foreach ($s in Stop-NetwatchBlockedApps $session.id $plan.apps) { Write-Log "stopped $s, which level '$($level.name)' blocks" }
        }
        if ($left -le 0) {
            $action = 'signed out'
            if (-not $DryRun) {
                Send-NetwatchMessage $session.id 'Your computer time is over for now. Signing you out.'
                Invoke-NetwatchSignOut $session.id
            }
            Write-Log "signed the child out: level '$($level.name)', $($usage.used) minute(s) used today"
        } else {
            foreach ($w in @($Config.warnMinutes | ForEach-Object { [int]$_ } | Sort-Object)) {
                if ($left -le $w -and $w -notin $usage.warned) {
                    $action = "warned ($left min left)"
                    if (-not $DryRun) { Send-NetwatchMessage $session.id "You have $left minute$(($left -eq 1) ? '' : 's') of computer time left. Save your work." }
                    $usage.warned = @($usage.warned + @($Config.warnMinutes | ForEach-Object { [int]$_ } | Where-Object { $_ -ge $left }) | Sort-Object -Unique)
                    break
                }
            }
        }
    }
    if (-not $DryRun) {
        Save-NetwatchUsage $usage
        Save-NetwatchJson (Join-Path $script:StateDir 'status.json') ([ordered]@{
            at = $Now.ToString('o'); level = $level.name; used = $usage.used; bonus = $usage.bonus
            idle = $idle ? ($idle.until ? $idle.until : 'until resumed') : $null
            left = ($left -eq [int]::MaxValue) ? $null : $left
            session = $session ? $session.state + ($session.locked ? ' (locked)' : '') : 'signed out'
            action = $action; changes = @($changes).Count
        })
    }
    [pscustomobject]@{ level = $level.name; idle = [bool]$idle; used = $usage.used; left = $left; session = $session; action = $action; changes = @($changes) }
}
