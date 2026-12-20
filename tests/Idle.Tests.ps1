#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/Idle.ps1: idle mode lifts every restriction, and ends when resumed or when its time is up.

BeforeAll { . (Join-Path $PSScriptRoot 'TestEnv.ps1') }
AfterAll { Remove-TestRoot }

Describe 'Idle mode' {
    BeforeEach {
        Reset-TestState
        Mock Invoke-NetwatchPlan { $script:LastPlan = $Plan; @() }
        Mock Get-NetwatchChildSession { @{ id = 2; state = 'Active'; locked = $false } }
        Mock Stop-NetwatchBlockedApps { @() }
        Mock Send-NetwatchMessage { }
        Mock Invoke-NetwatchSignOut { }
        $config = New-TestConfig @{ defaultLevel = 'lockdown' }
        $now = [datetime]'2026-12-19 12:00'
    }
    It 'holds no restriction: no policy but Tailscale''s, no site, no program, no DNS' {
        Set-NetwatchIdle $null 'parent-phone' $now
        $null = Invoke-NetwatchTick $config $now
        $script:LastPlan.level | Should -Be 'idle'
        @($script:LastPlan.registry.name) | Should -Be @('UnattendedMode')
        $script:LastPlan.sites | Should -BeNullOrEmpty
        $script:LastPlan.apps | Should -BeNullOrEmpty
        $script:LastPlan.dns | Should -BeNullOrEmpty
    }
    It 'keeps not even Tailscale''s policy when the baseline does not hold it' {
        $plan = New-NetwatchIdlePlan (New-TestConfig @{ baseline = @('no-registry-editor') })
        $plan.registry | Should -BeNullOrEmpty
    }
    It 'counts no time, warns no one and signs no one out, even under lockdown' {
        Set-NetwatchIdle $null 'parent-phone' $now
        $r = Invoke-NetwatchTick $config $now
        $r.idle | Should -BeTrue
        $r.used | Should -Be 0
        $r.left | Should -Be ([int]::MaxValue)
        Should -Invoke Invoke-NetwatchSignOut -Times 0
        Should -Invoke Send-NetwatchMessage -Times 0
        Should -Invoke Stop-NetwatchBlockedApps -Times 0
        (Read-NetwatchJson (Join-Path $StateDir 'status.json')).idle | Should -Be 'until resumed'
    }
    It 'ends at the time given, and the level applies again' {
        Set-NetwatchIdle $now.AddHours(1) 'parent-phone' $now
        (Invoke-NetwatchTick $config $now.AddMinutes(59)).idle | Should -BeTrue
        $r = Invoke-NetwatchTick $config $now.AddMinutes(60)
        $r.idle | Should -BeFalse
        $r.action | Should -Be 'signed out'
    }
    It 'ends when resumed, and keeps the level a parent chose' {
        Set-NetwatchLevelChoice 'teen' $null 'parent-phone' (Get-NetwatchLevels) $now
        Set-NetwatchIdle $null 'parent-phone' $now
        Clear-NetwatchIdle 'parent-phone' $now
        Get-NetwatchIdle $now | Should -BeNullOrEmpty
        (Invoke-NetwatchTick $config $now).level | Should -Be 'teen'
    }
    It 'records who switched it, both ways' {
        Set-NetwatchIdle $null 'parent-phone' $now
        Clear-NetwatchIdle 'mums-laptop' $now
        $a = @(Get-NetwatchAudit)
        $a[-2].action | Should -Be 'idle'; $a[-2].who | Should -Be 'parent-phone'
        $a[-1].action | Should -Be 'resume'; $a[-1].who | Should -Be 'mums-laptop'
    }
    It 'treats a broken state file as not idle, so restrictions hold' {
        Set-Content (Join-Path $StateDir 'idle.json') '{ broken'
        Get-NetwatchIdle $now | Should -BeNullOrEmpty
    }
}
