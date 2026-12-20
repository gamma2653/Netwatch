#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/Levels.ps1: per-day settings, hours, a parent's choice and when it runs out.

BeforeAll { . (Join-Path $PSScriptRoot 'TestEnv.ps1') }
AfterAll { Remove-TestRoot }

Describe 'The shipped levels' {
    It 'have no problems' { Test-NetwatchLevels (Get-NetwatchLevels) | Should -BeNullOrEmpty }
    It 'include lockdown, which allows nothing on any day' {
        $l = (Get-NetwatchLevels)['lockdown']
        foreach ($d in 0..6) { Get-NetwatchHoursLeft $l ([datetime]'2026-01-04 12:00').AddDays($d) | Should -Be 0 }
    }
}

Describe 'levels.local' {
    AfterEach { Remove-Item -LiteralPath (Join-Path $Root 'levels.local') -Recurse -Force -ErrorAction SilentlyContinue }
    It 'takes the place of a shipped level of the same name, and adds new ones' {
        $local = Join-Path $Root 'levels.local'; New-Item -ItemType Directory -Force $local | Out-Null
        @{ description = 'ours'; dailyMinutes = 45 } | ConvertTo-Json | Set-Content (Join-Path $local 'young.json')
        @{ description = 'weekend away' } | ConvertTo-Json | Set-Content (Join-Path $local 'trip.json')
        $l = Get-NetwatchLevels
        $l['young'].description | Should -Be 'ours'
        $l.Contains('trip') | Should -BeTrue
        $l.Contains('teen') | Should -BeTrue
    }
    It 'reports a broken local file' {
        $local = Join-Path $Root 'levels.local'; New-Item -ItemType Directory -Force $local | Out-Null
        Set-Content (Join-Path $local 'teen.json') '{ nope'
        Test-NetwatchLevels (Get-NetwatchLevels) | Should -Contain 'levels.local/teen.json: not a JSON object'
    }
}

Describe 'Get-NetwatchDayValue' {
    BeforeAll { $sat = [datetime]'2026-12-19 10:00'; $mon = [datetime]'2026-12-21 10:00' }
    It 'takes the day, then weekday or weekend, then all' {
        $spec = @{ sat = 1; weekend = 2; weekday = 3; all = 4 }
        Get-NetwatchDayValue $spec $sat | Should -Be 1
        Get-NetwatchDayValue $spec $mon | Should -Be 3
        Get-NetwatchDayValue @{ weekend = 2; all = 4 } $mon | Should -Be 4
    }
    It 'gives one value for every day, and nothing for no setting' {
        Get-NetwatchDayValue 90 $mon | Should -Be 90
        Get-NetwatchDayValue $null $mon | Should -BeNullOrEmpty
    }
    It 'keeps a list of hours whole' {
        $v = Get-NetwatchDayValue @{ all = @('07:00-08:00', '15:00-19:00') } $mon
        @($v).Count | Should -Be 2
    }
}

Describe 'Get-NetwatchHoursLeft' {
    BeforeAll { $level = @{ hours = @{ all = @('07:00-08:00', '15:00-19:30') } } }
    It 'counts to the end of the window it is in' {
        Get-NetwatchHoursLeft $level ([datetime]'2026-12-21 07:50') | Should -Be 10
        Get-NetwatchHoursLeft $level ([datetime]'2026-12-21 19:00') | Should -Be 30
    }
    It 'is 0 between windows and at the end' {
        Get-NetwatchHoursLeft $level ([datetime]'2026-12-21 08:00') | Should -Be 0
        Get-NetwatchHoursLeft $level ([datetime]'2026-12-21 19:30') | Should -Be 0
    }
    It 'has no limit without hours, and allows nothing with an empty list' {
        Get-NetwatchHoursLeft @{} ([datetime]'2026-12-21 03:00') | Should -Be ([int]::MaxValue)
        Get-NetwatchHoursLeft @{ hours = @{ all = @() } } ([datetime]'2026-12-21 12:00') | Should -Be 0
    }
}

Describe 'ConvertTo-NetwatchSpan' {
    It 'reads "<t>"' -ForEach @(
        @{ t = '07:30-19:00'; s = 450; e = 1140 }, @{ t = '0:00-24:00'; s = 0; e = 1440 }
    ) { $r = ConvertTo-NetwatchSpan $t; $r.start | Should -Be $s; $r.end | Should -Be $e }
    It 'refuses "<t>"' -ForEach @(@{ t = '19:00-07:00' }, @{ t = '07:60-08:00' }, @{ t = '7-8' }, @{ t = '00:00-24:01' }) {
        ConvertTo-NetwatchSpan $t | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-NetwatchUntil' {
    BeforeAll { $now = [datetime]'2026-12-19 20:00' }
    It 'reads "<t>"' -ForEach @(
        @{ t = '90m'; want = '2026-12-19 21:30' }, @{ t = '2h'; want = '2026-12-19 22:00' }
        @{ t = '21:15'; want = '2026-12-19 21:15' }, @{ t = '07:00'; want = '2026-12-20 07:00' }
        @{ t = 'tomorrow'; want = '2026-12-20 00:00' }
    ) { ConvertTo-NetwatchUntil $t $now | Should -Be ([datetime]$want) }
    It 'gives nothing (until changed) for nothing' { ConvertTo-NetwatchUntil '' $now | Should -BeNullOrEmpty }
    It 'refuses what it cannot read, and a time gone by' {
        { ConvertTo-NetwatchUntil 'soonish' $now } | Should -Throw
        { ConvertTo-NetwatchUntil '2020-01-01T00:00:00' $now } | Should -Throw
    }
}

Describe 'The level in force' {
    BeforeEach { Reset-TestState }
    BeforeAll { $levels = Get-NetwatchLevels; $config = New-TestConfig; $now = [datetime]'2026-12-19 20:00' }
    It 'is the default with no choice' { (Get-NetwatchActiveLevel $config $levels $now).name | Should -Be 'young' }
    It 'is a parent''s choice until it runs out' {
        Set-NetwatchLevelChoice 'teen' $now.AddHours(1) 'parent-phone' $levels $now
        (Get-NetwatchActiveLevel $config $levels $now.AddMinutes(59)).name | Should -Be 'teen'
        (Get-NetwatchActiveLevel $config $levels $now.AddMinutes(60)).name | Should -Be 'young'
    }
    It 'is a choice without an end until it is changed back' {
        Set-NetwatchLevelChoice 'open' $null 'parent-phone' $levels $now
        (Get-NetwatchActiveLevel $config $levels $now.AddDays(30)).name | Should -Be 'open'
        Set-NetwatchLevelChoice 'default' $null 'parent-phone' $levels $now
        (Get-NetwatchActiveLevel $config $levels $now).name | Should -Be 'young'
    }
    It 'records who chose it' {
        Set-NetwatchLevelChoice 'teen' $null 'parent-phone' $levels $now
        @(Get-NetwatchAudit)[-1].who | Should -Be 'parent-phone'
    }
    It 'refuses a level that does not exist' { { Set-NetwatchLevelChoice 'nope' $null 'x' $levels $now } | Should -Throw '*no level*' }
    It 'falls back to lockdown, never to no limits, when the default is missing' {
        (Get-NetwatchActiveLevel (New-TestConfig @{ defaultLevel = 'gone' }) $levels $now).name | Should -Be 'lockdown'
        $none = Get-NetwatchActiveLevel $config ([ordered]@{}) $now
        Get-NetwatchHoursLeft $none $now | Should -Be 0
    }
    It 'treats a broken state file as no choice' {
        Set-Content (Join-Path $StateDir 'level.json') '{ not json'
        (Get-NetwatchActiveLevel $config $levels $now).name | Should -Be 'young'
    }
}

Describe 'Test-NetwatchLevels' {
    It 'names what is wrong' {
        $dir = Join-Path $Root 'bad-levels'; New-Item -ItemType Directory -Force $dir | Out-Null
        Copy-Item (Join-Path $LevelsDir 'lockdown.json') $dir
        @{ hours = @{ all = @('9-5') }; dailyMinutes = 'lots'; policies = @('no-fun'); blockApps = @('steam'); blockSites = @('http://x.com'); dns = 'magic' } |
            ConvertTo-Json -Depth 4 | Set-Content (Join-Path $dir 'bad.json')
        $p = Test-NetwatchLevels (Get-NetwatchLevels $dir) $dir
        $p | Should -Contain "bad: hours '9-5' is not HH:mm-HH:mm"
        $p | Should -Contain "bad: dailyMinutes 'lots' is not a whole number"
        $p | Should -Contain "bad: no policy is called 'no-fun'"
        ($p -join "`n") | Should -Match "blockApps 'steam'"
        ($p -join "`n") | Should -Match "blockSites 'http://x.com'"
        ($p -join "`n") | Should -Match "dns 'magic'"
    }
}
