#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/Tick.ps1: screen time, warnings, signing out, extensions.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestEnv.ps1')
    $script:Session = $null
}
AfterAll { Remove-TestRoot }

Describe 'Invoke-NetwatchTick' {
    BeforeEach {
        Reset-TestState
        Mock Invoke-NetwatchPlan { @() }
        Mock Get-NetwatchChildSession { $script:Session }
        Mock Stop-NetwatchBlockedApps { @() }
        Mock Send-NetwatchMessage { }
        Mock Invoke-NetwatchSignOut { }
        $script:Session = @{ id = 2; state = 'Active'; locked = $false }
        $config = New-TestConfig @{ defaultLevel = 'teen' }      # Saturday 07:00-23:00, 360 minutes
        $sat = [datetime]'2026-12-19 12:00'
    }
    It 'counts a minute once, however often it runs' {
        $null = Invoke-NetwatchTick $config $sat
        $null = Invoke-NetwatchTick $config $sat.AddSeconds(20)
        (Invoke-NetwatchTick $config $sat.AddMinutes(1)).used | Should -Be 2
    }
    It 'does not count a locked or disconnected session' {
        $script:Session = @{ id = 2; state = 'Active'; locked = $true }
        (Invoke-NetwatchTick $config $sat).used | Should -Be 0
        $script:Session = @{ id = 2; state = 'Disc'; locked = $false }
        (Invoke-NetwatchTick $config $sat.AddMinutes(1)).used | Should -Be 0
    }
    It 'starts the count again on a new day' {
        $null = Invoke-NetwatchTick $config $sat
        (Invoke-NetwatchTick $config $sat.AddDays(1)).used | Should -Be 1
    }
    It 'warns once at 5 minutes and once at 1, then signs out' {
        $null = Invoke-NetwatchTick $config ([datetime]'2026-12-19 22:55')
        $null = Invoke-NetwatchTick $config ([datetime]'2026-12-19 22:56')
        Should -Invoke Send-NetwatchMessage -Times 1
        $null = Invoke-NetwatchTick $config ([datetime]'2026-12-19 22:59')
        Should -Invoke Send-NetwatchMessage -Times 2
        (Invoke-NetwatchTick $config ([datetime]'2026-12-19 23:00')).action | Should -Be 'signed out'
        Should -Invoke Invoke-NetwatchSignOut -Times 1 -ParameterFilter { $SessionId -eq 2 }
    }
    It 'signs out when the day''s minutes are used up' {
        Save-NetwatchUsage @{ date = '2026-12-19'; used = 360; bonus = 0; warned = @(5, 1) }
        (Invoke-NetwatchTick $config $sat).action | Should -Be 'signed out'
    }
    It 'signs out a disconnected session too, which still runs the child''s programs' {
        $script:Session = @{ id = 2; state = 'Disc'; locked = $false }
        $null = Invoke-NetwatchTick $config ([datetime]'2026-12-19 23:30')
        Should -Invoke Invoke-NetwatchSignOut -Times 1
    }
    It 'stops blocked programs' {
        $null = Invoke-NetwatchTick $config $sat
        Should -Invoke Stop-NetwatchBlockedApps -Times 1 -ParameterFilter { $SessionId -eq 2 -and 'tor.exe' -in $Apps }
    }
    It 'does nothing to the session with -DryRun' {
        $null = Invoke-NetwatchTick $config ([datetime]'2026-12-19 23:30') -DryRun
        Should -Invoke Invoke-NetwatchSignOut -Times 0
        Should -Invoke Stop-NetwatchBlockedApps -Times 0
        Test-Path (Join-Path $StateDir 'usage.json') | Should -BeFalse
    }
    It 'writes the status the control page shows' {
        $null = Invoke-NetwatchTick $config $sat
        $s = Read-NetwatchJson (Join-Path $StateDir 'status.json')
        $s.level | Should -Be 'teen'; $s.used | Should -Be 1; $s.left | Should -Be 359; $s.session | Should -Be 'Active'
    }
}

Describe 'Add-NetwatchExtension' {
    BeforeEach { Reset-TestState; $level = (Get-NetwatchLevels)['teen']; $late = [datetime]'2026-12-19 23:10' }
    It 'gives time outside the hours, and more of the day''s allowance' {
        Get-NetwatchMinutesLeft $level (Get-NetwatchUsage $late) $late | Should -Be 0
        Add-NetwatchExtension 30 'parent-phone' $late
        Get-NetwatchMinutesLeft $level (Get-NetwatchUsage $late) $late | Should -Be 30
        Get-NetwatchMinutesLeft $level (Get-NetwatchUsage $late) $late.AddMinutes(30) | Should -Be 0
    }
    It 'adds to an extension still running' {
        Add-NetwatchExtension 30 'p' $late
        Add-NetwatchExtension 15 'p' $late.AddMinutes(10)
        Get-NetwatchMinutesLeft $level (Get-NetwatchUsage $late) $late.AddMinutes(10) | Should -Be 35
    }
    It 'raises a used-up allowance' {
        Save-NetwatchUsage @{ date = '2026-12-19'; used = 360; bonus = 0 }
        $noon = [datetime]'2026-12-19 12:00'
        Add-NetwatchExtension 20 'p' $noon
        Get-NetwatchMinutesLeft $level (Get-NetwatchUsage $noon) $noon | Should -Be 20
    }
    It 'refuses <m> minutes' -ForEach @(@{ m = 0 }, @{ m = 721 }) { { Add-NetwatchExtension $m 'p' } | Should -Throw }
}

Describe 'Invoke-NetwatchLocked' {
    It 'runs the block and gives back what it gave' { Invoke-NetwatchLocked { 42 } | Should -Be 42 }
    It 'lets go of the lock when the block throws' {
        { Invoke-NetwatchLocked { throw 'x' } } | Should -Throw
        Invoke-NetwatchLocked { 'again' } -TimeoutMs 1000 | Should -Be 'again'
    }
}
