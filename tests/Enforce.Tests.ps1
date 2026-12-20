#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/Enforce.ps1, with every call that changes the system replaced.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestEnv.ps1')
    $script:Reg = @{}
    function Set-TestRegistry { $script:Reg = @{} }
}
AfterAll { Remove-TestRoot }

Describe 'Invoke-NetwatchPlan' {
    BeforeEach {
        Reset-TestState
        Set-TestRegistry
        Remove-Item -LiteralPath $HostsFile -Force -ErrorAction SilentlyContinue
        Set-Content -LiteralPath $HostsFile "127.0.0.1 localhost"
        Mock Get-NetwatchChildSid { 'S-1-5-21-1' }
        Mock Test-NetwatchUserHive { $true }
        Mock Get-NetwatchRegistryValue { $script:Reg["$Key|$Name"] }
        Mock Set-NetwatchRegistryValue { $script:Reg["$Key|$Name"] = $Value }
        Mock Remove-NetwatchRegistryValue { $script:Reg.Remove("$Key|$Name") }
        Mock Get-NetwatchDnsServers { @{ '7' = @('192.168.1.1') } }
        Mock Set-NetwatchDnsServers { }
        $config = New-TestConfig
    }
    It 'sets what differs and leaves what is already right' {
        $plan = New-NetwatchPlan @{ name = 't'; policies = @('no-task-manager') } $config
        $first = Invoke-NetwatchPlan $plan $config
        $first.Count | Should -BeGreaterThan 1
        $script:Reg['Registry::HKEY_USERS\S-1-5-21-1\Software\Microsoft\Windows\CurrentVersion\Policies\System|DisableTaskMgr'] | Should -Be 1
        Invoke-NetwatchPlan $plan $config | Should -BeNullOrEmpty
    }
    It 'puts back a value the child removed' {
        $plan = New-NetwatchPlan @{ name = 't'; policies = @('no-task-manager') } $config
        $null = Invoke-NetwatchPlan $plan $config
        $script:Reg.Remove('Registry::HKEY_USERS\S-1-5-21-1\Software\Microsoft\Windows\CurrentVersion\Policies\System|DisableTaskMgr')
        Invoke-NetwatchPlan $plan $config | Should -Match 'DisableTaskMgr'
    }
    It 'removes only what it set itself when a level is lowered' {
        $script:Reg['Registry::HKEY_USERS\S-1-5-21-1\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer|NoRun'] = 1   # set by hand
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'a'; policies = @('no-task-manager') } $config) $config
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'b'; policies = @() } $config) $config
        $script:Reg.Keys | Should -Not -Contain 'Registry::HKEY_USERS\S-1-5-21-1\Software\Microsoft\Windows\CurrentVersion\Policies\System|DisableTaskMgr'
        $script:Reg.Keys | Should -Contain 'Registry::HKEY_USERS\S-1-5-21-1\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer|NoRun'
        $script:Reg.Keys | Should -Contain 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Tailscale|UnattendedMode'   # baseline stays
    }
    It 'waits for the child to sign in before touching their hive, and still removes it later' {
        Mock Test-NetwatchUserHive { $false }
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'a'; policies = @('no-task-manager') } $config) $config
        $script:Reg.Keys | Where-Object { $_ -like '*HKEY_USERS*' } | Should -BeNullOrEmpty
        Mock Test-NetwatchUserHive { $true }
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'a'; policies = @('no-task-manager') } $config) $config
        Mock Test-NetwatchUserHive { $false }
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'b' } $config) $config
        $script:Reg.Keys | Should -Contain 'Registry::HKEY_USERS\S-1-5-21-1\Software\Microsoft\Windows\CurrentVersion\Policies\System|DisableTaskMgr'
        Mock Test-NetwatchUserHive { $true }
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'b' } $config) $config
        $script:Reg.Keys | Should -Not -Contain 'Registry::HKEY_USERS\S-1-5-21-1\Software\Microsoft\Windows\CurrentVersion\Policies\System|DisableTaskMgr'
    }
    It 'changes nothing with -DryRun' {
        $changes = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 't'; policies = @('no-task-manager'); blockSites = @('x.com'); dns = 'family' } $config) $config -DryRun
        $changes | Should -Not -BeNullOrEmpty
        $script:Reg.Count | Should -Be 0
        Get-Content $HostsFile -Raw | Should -Not -Match 'x.com'
        Should -Invoke Set-NetwatchDnsServers -Times 0
        Test-Path (Join-Path $StateDir 'applied.json') | Should -BeFalse
    }
    It 'sets the DNS of a level, and resets only what it set when the level has none' {
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'a'; dns = 'family' } $config) $config
        Should -Invoke Set-NetwatchDnsServers -Times 1 -ParameterFilter { $Servers -join ',' -eq '1.1.1.3,1.0.0.3' }
        Mock Get-NetwatchDnsServers { @{ '7' = @('1.1.1.3', '1.0.0.3'); '9' = @('9.9.9.9') } }
        $null = Invoke-NetwatchPlan (New-NetwatchPlan @{ name = 'b' } $config) $config
        Should -Invoke Set-NetwatchDnsServers -Times 1 -ParameterFilter { $IfIndex -eq '7' -and -not $Servers }
        Should -Invoke Set-NetwatchDnsServers -Times 0 -ParameterFilter { $IfIndex -eq '9' }
    }
}

Describe 'Get-NetwatchHostsText' {
    It 'adds a block, replaces it, and takes it away, keeping the rest' {
        $one = Get-NetwatchHostsText "127.0.0.1 localhost`r`n" @('a.com')
        $one | Should -Match '0\.0\.0\.0 a\.com'
        $two = Get-NetwatchHostsText $one @('b.com')
        $two | Should -Not -Match 'a\.com'
        $two | Should -Match '0\.0\.0\.0 b\.com'
        (Get-NetwatchHostsText $two @()) | Should -Be "127.0.0.1 localhost`r`n"
    }
}

Describe 'Get-NetwatchChildSession' {
    BeforeAll {
        Mock Test-NetwatchSessionLocked { $false }
    }
    It 'finds an active session' {
        Mock Get-NetwatchSessionList { ' USERNAME              SESSIONNAME        ID  STATE   IDLE TIME  LOGON TIME', '>kid                   console             2  Active      none   12/19/2026 3:00 PM' }
        $s = Get-NetwatchChildSession 'PC\kid'
        $s.id | Should -Be 2; $s.state | Should -Be 'Active'; $s.locked | Should -BeFalse
    }
    It 'finds a disconnected one, which has no session name' {
        Mock Get-NetwatchSessionList { ' USERNAME              SESSIONNAME        ID  STATE   IDLE TIME  LOGON TIME', ' parent                console             1  Active      none   12/19/2026 3:00 PM', ' kid                                       3  Disc        1:02   12/19/2026 3:00 PM' }
        (Get-NetwatchChildSession 'kid').state | Should -Be 'Disc'
    }
    It 'tells a locked session' {
        Mock Get-NetwatchSessionList { ' USERNAME SESSIONNAME ID STATE', ' kid console 2 Active none' }
        Mock Test-NetwatchSessionLocked { $true }
        (Get-NetwatchChildSession 'kid').locked | Should -BeTrue
    }
    It 'gives nothing when the child is not signed in, or not set' {
        Mock Get-NetwatchSessionList { ' USERNAME SESSIONNAME ID STATE', ' kiddo console 2 Active none' }
        Get-NetwatchChildSession 'kid' | Should -BeNullOrEmpty
        Get-NetwatchChildSession '' | Should -BeNullOrEmpty
    }
}

Describe 'Stop-NetwatchBlockedApps' {
    It 'stops blocked programs in the session, whatever their case' {
        Mock Get-NetwatchSessionProcesses { @([pscustomobject]@{ Id = 1; Name = 'Steam' }, [pscustomobject]@{ Id = 2; Name = 'notepad' }) }
        Mock Stop-NetwatchProcess { }
        Stop-NetwatchBlockedApps 2 @('steam.exe') | Should -Be @('Steam.exe')
        Should -Invoke Stop-NetwatchProcess -Times 1 -ParameterFilter { $Process.Id -eq 1 }
    }
}
