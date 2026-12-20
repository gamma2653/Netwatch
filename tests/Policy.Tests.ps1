#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/Policy.ps1: a level as a plan.

BeforeAll { . (Join-Path $PSScriptRoot 'TestEnv.ps1') }
AfterAll { Remove-TestRoot }

Describe 'New-NetwatchPlan' {
    BeforeAll { $config = New-TestConfig }
    It 'always holds the baseline, even for the open level' {
        $plan = New-NetwatchPlan (Get-NetwatchLevels)['open'] $config
        $plan.registry.name | Should -Contain 'DisableRegistryTools'
        $plan.registry.name | Should -Contain 'UnattendedMode'
        $plan.registry.name | Should -Contain 'DnsOverHttpsMode'
        $plan.apps | Should -BeNullOrEmpty
        $plan.dns | Should -BeNullOrEmpty
    }
    It 'gives the stricter value when two policies set the same one' {
        $plan = New-NetwatchPlan @{ name = 't'; policies = @('youtube-moderate', 'youtube-strict') } $config
        @($plan.registry | Where-Object name -eq 'ForceYouTubeRestrict').value | Should -Be @(2, 2)
        $plan = New-NetwatchPlan @{ name = 't'; policies = @('youtube-strict', 'youtube-moderate') } $config
        @($plan.registry | Where-Object name -eq 'ForceYouTubeRestrict').value | Should -Be @(2, 2)
    }
    It 'lists blocked programs once each, for Explorer too' {
        $plan = New-NetwatchPlan @{ name = 't'; policies = @('no-powershell'); blockApps = @('Steam.exe', 'pwsh.exe') } $config
        $plan.apps | Should -Be @('powershell.exe', 'powershell_ise.exe', 'pwsh.exe', 'steam.exe')   # ordinal: '.' before '_'
        ($plan.registry | Where-Object { $_.path -like '*\DisallowRun' }).value | Should -Be $plan.apps
        ($plan.registry | Where-Object name -eq 'DisallowRun').value | Should -Be 1
    }
    It 'blocks a site with and without www' {
        (New-NetwatchPlan @{ name = 't'; blockSites = @('Example.com', 'www.other.org') } $config).sites | Should -Be @('example.com', 'www.example.com', 'www.other.org')
    }
    It 'names DNS servers for "family"' {
        (New-NetwatchPlan @{ name = 't'; dns = 'family' } $config).dns | Should -Be @('1.1.1.3', '1.0.0.3')
    }
    It 'skips a policy it does not know rather than stopping' {
        { New-NetwatchPlan @{ name = 't'; policies = @('no-such-thing') } $config } | Should -Not -Throw
    }
}

Describe 'The policy catalog' {
    It 'puts every value in the machine or the child''s scope, with a type' {
        foreach ($p in (Get-NetwatchPolicyCatalog).Values) {
            foreach ($v in $p.values) {
                $v.scope | Should -BeIn 'machine', 'user'
                $v.type | Should -BeIn 'DWord', 'String'
            }
        }
    }
}
