# Levels: how much the child may do. Each is a file levels/<name>.json (or levels.local/<name>.json,
# this computer's own, which takes the place of a shipped level of the same name):
#
#   {
#     "description":  "one line for the control page",
#     "hours":        { "weekday": ["07:00-08:00", "15:00-19:30"], "weekend": ["08:00-20:00"] },
#     "dailyMinutes": { "weekday": 60, "weekend": 120 },
#     "policies":     ["no-task-manager", "safe-search", ...],     (lib/Policy.ps1 has the catalog)
#     "blockApps":    ["steam.exe"],
#     "blockSites":   ["reddit.com"],
#     "dns":          "family" | "default"
#   }
#
# "hours" and "dailyMinutes" are given per day as "mon".."sun", else "weekday"/"weekend", else
# "all", or as one value for every day. Absent or null means no limit; an empty list of hours
# means not at all that day. A day's hours may end at "24:00".
#
# The level in force is the one a parent set (state/level.json), until the time they gave runs
# out; otherwise config's defaultLevel. A level that is missing or broken falls back to
# "lockdown", never to no limits: when in doubt Netwatch fails closed.

$NetwatchDayKeys = 'sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'
$NetwatchFallbackLevel = 'lockdown'

function Get-NetwatchLevelFiles([string]$Dir = $script:LevelsDir) {
    # The level files: levels/, then levels.local/ beside it. A file in levels.local/ takes the
    # place of the shipped level of the same name. levels/ is replaced by every update
    # (lib/Update.ps1); levels.local/ is this computer's own and never touched.
    $local = Join-Path (Split-Path $Dir -Parent) 'levels.local'
    foreach ($d in $Dir, $local) { Get-ChildItem -LiteralPath $d -Filter *.json -ErrorAction SilentlyContinue | Sort-Object Name }
}

function Get-NetwatchLevels([string]$Dir = $script:LevelsDir) {
    # Every level by name. A file that is not JSON is left out (Test-NetwatchLevels reports it).
    $out = [ordered]@{}
    foreach ($f in Get-NetwatchLevelFiles $Dir) {
        $l = Read-NetwatchJson $f.FullName
        if ($l -is [System.Collections.IDictionary]) { $l.name = $f.BaseName; $out[$f.BaseName] = $l }
    }
    $out
}

function Get-NetwatchDayValue($Spec, [datetime]$Date) {
    # The value of a per-day setting for $Date's day. A list comes back whole (an empty one too),
    # so assign the result before wrapping it in @().
    if ($null -eq $Spec) { return $null }
    if ($Spec -isnot [System.Collections.IDictionary]) { return , $Spec }
    $day = $NetwatchDayKeys[[int]$Date.DayOfWeek]
    $part = ($Date.DayOfWeek -in 'Saturday', 'Sunday') ? 'weekend' : 'weekday'
    foreach ($k in $day, $part, 'all') { if ($Spec.Contains($k)) { return , $Spec[$k] } }
    $null
}

function ConvertTo-NetwatchSpan([string]$Text) {
    # "07:30-19:00" as @{ start; end } in minutes from midnight, or $null.
    if ($Text -notmatch '^\s*(\d{1,2}):(\d{2})\s*-\s*(\d{1,2}):(\d{2})\s*$') { return $null }
    $s = [int]$Matches[1] * 60 + [int]$Matches[2]; $e = [int]$Matches[3] * 60 + [int]$Matches[4]
    if ([int]$Matches[2] -gt 59 -or [int]$Matches[4] -gt 59 -or $s -ge $e -or $e -gt 1440) { return $null }
    @{ start = $s; end = $e }
}

function Get-NetwatchHoursLeft($Level, [datetime]$Now = (Get-Date)) {
    # Minutes until the allowed hours end, counted from $Now: [int]::MaxValue with no limit on
    # hours, 0 outside them. Windows that touch (one ends at 24:00, tomorrow's starts at 00:00)
    # are not joined: the child is warned at midnight, which is rare and harmless.
    $hours = Get-NetwatchDayValue $Level.hours $Now
    if ($null -eq $hours) { return [int]::MaxValue }
    $m = $Now.Hour * 60 + $Now.Minute
    foreach ($h in @($hours)) {
        $span = ConvertTo-NetwatchSpan $h
        if ($span -and $m -ge $span.start -and $m -lt $span.end) { return $span.end - $m }
    }
    0
}

function Get-NetwatchDailyMinutes($Level, [datetime]$Now = (Get-Date)) {
    # The day's allowance in minutes, or $null when the level has none.
    $v = Get-NetwatchDayValue $Level.dailyMinutes $Now
    ($null -eq $v) ? $null : [int]$v
}

function Test-NetwatchLevels([System.Collections.IDictionary]$Levels, [string]$Dir = $script:LevelsDir) {
    # Every problem with the level files, as text. None: @().
    $problems = [System.Collections.Generic.List[string]]::new()
    foreach ($f in Get-NetwatchLevelFiles $Dir) {
        if (-not $Levels.Contains($f.BaseName) -or -not (Read-NetwatchJson $f.FullName)) { $problems.Add("$($f.Directory.Name)/$($f.Name): not a JSON object") }
    }
    if (-not $Levels.Contains($NetwatchFallbackLevel)) { $problems.Add("there is no '$NetwatchFallbackLevel' level, which is used when a level cannot be") }
    $known = @(Get-NetwatchPolicyNames)                                           # lib/Policy.ps1
    foreach ($l in $Levels.Values) {
        $n = $l.name
        $badHours = $null; $badMinutes = $null
        foreach ($d in @(0..6)) {
            $date = [datetime]::new(2026, 1, 4).AddDays($d)                      # a Sunday, then the week
            # Assigned first: the comma that keeps a list whole on return would make @(...) a list of one list.
            $hours = Get-NetwatchDayValue $l.hours $date
            $badHours ??= @($hours) | Where-Object { $null -ne $_ -and -not (ConvertTo-NetwatchSpan $_) } | Select-Object -First 1
            $min = Get-NetwatchDayValue $l.dailyMinutes $date
            if ($null -ne $min -and "$min" -notmatch '^\d+$') { $badMinutes ??= $min }
        }
        if ($badHours) { $problems.Add("${n}: hours '$badHours' is not HH:mm-HH:mm") }
        if ($null -ne $badMinutes) { $problems.Add("${n}: dailyMinutes '$badMinutes' is not a whole number") }
        foreach ($p in @($l.policies)) { if ($p -and $p -notin $known) { $problems.Add("${n}: no policy is called '$p'") } }
        foreach ($a in @($l.blockApps)) { if ($a -and $a -notmatch '^[\w .+-]+\.exe$') { $problems.Add("${n}: blockApps '$a' is not a program file name") } }
        foreach ($s in @($l.blockSites)) { if ($s -and $s -notmatch '^(?=.{1,253}$)([a-z0-9-]{1,63}\.)+[a-z]{2,63}$') { $problems.Add("${n}: blockSites '$s' is not a domain name") } }
        if ($l.dns -and $l.dns -notin @(Get-NetwatchDnsNames)) { $problems.Add("${n}: dns '$($l.dns)' is not one of $((Get-NetwatchDnsNames) -join ', ')") }
    }
    @($problems)
}

function ConvertTo-NetwatchUntil([string]$Text, [datetime]$Now = (Get-Date)) {
    # When a parent's choice runs out: "90m", "2h", "21:00" (the next time it is that), "tomorrow"
    # (the next midnight), or an ISO time. Empty: $null, meaning until changed. Bad: throws.
    $t = "$Text".Trim().ToLowerInvariant()
    if (-not $t -or $t -in 'forever', 'always') { return $null }
    if ($t -match '^(\d{1,4})\s*m(in(utes?)?)?$') { return $Now.AddMinutes([int]$Matches[1]) }
    if ($t -match '^(\d{1,3})\s*h((ou)?rs?)?$') { return $Now.AddHours([int]$Matches[1]) }
    if ($t -eq 'tomorrow') { return $Now.Date.AddDays(1) }
    if ($t -match '^(\d{1,2}):(\d{2})$' -and [int]$Matches[1] -lt 24 -and [int]$Matches[2] -lt 60) {
        $at = $Now.Date.AddHours([int]$Matches[1]).AddMinutes([int]$Matches[2])
        return ($at -le $Now) ? $at.AddDays(1) : $at
    }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse($Text, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed) -and $parsed -gt $Now) { return $parsed.ToLocalTime() }
    throw "Cannot tell when '$Text' is: give 90m, 2h, 21:00, tomorrow or a date and time to come."
}

function Get-NetwatchLevelChoice([datetime]$Now = (Get-Date)) {
    # A parent's choice as it stands: @{ level; until; by } or $null when there is none, or it ran out.
    $c = Read-NetwatchJson (Join-Path $script:StateDir 'level.json')
    if (-not $c -or -not $c.level) { return $null }
    if ($c.until) {
        $until = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$c.until, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$until)) { return $null }
        # Saved as local time without an offset; only a time that says it is UTC is converted.
        if ($until.Kind -eq 'Utc') { $until = $until.ToLocalTime() }
        if ($until -le $Now) { return $null }
    }
    $c
}

function Get-NetwatchActiveLevel($Config, [System.Collections.IDictionary]$Levels, [datetime]$Now = (Get-Date)) {
    # The level in force: a parent's unexpired choice, else the default; lockdown if that is missing.
    $choice = Get-NetwatchLevelChoice $Now
    $name = $choice ? $choice.level : $Config.defaultLevel
    if ($Levels.Contains($name)) { return $Levels[$name] }
    if ($Levels.Contains($NetwatchFallbackLevel)) { return $Levels[$NetwatchFallbackLevel] }
    # No level files at all: nothing is allowed.
    @{ name = $NetwatchFallbackLevel; description = 'built in: no level files could be read'; hours = @{ all = @() }; policies = @() }
}

function Set-NetwatchLevelChoice([string]$Level, $Until, [string]$By, [System.Collections.IDictionary]$Levels, [datetime]$Now = (Get-Date)) {
    # A parent sets the level, until $Until ($null: until changed). "default" clears the choice.
    if ($Level -eq 'default') {
        Remove-Item -LiteralPath (Join-Path $script:StateDir 'level.json') -Force -ErrorAction SilentlyContinue
        Add-NetwatchAudit $By 'level' 'back to the default' $Now
        return
    }
    if (-not $Levels.Contains($Level)) { throw "There is no level '$Level'. The levels: $($Levels.Keys -join ', ')." }
    Save-NetwatchJson (Join-Path $script:StateDir 'level.json') @{ level = $Level; until = ($Until ? ([datetime]$Until).ToString('o') : $null); by = $By; at = $Now.ToString('o') }
    Add-NetwatchAudit $By 'level' ($Until ? "$Level until $(([datetime]$Until).ToString('ddd HH:mm'))" : "$Level until changed") $Now
}
