#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/Tailnet.ps1: who may use the control page.

BeforeAll { . (Join-Path $PSScriptRoot 'TestEnv.ps1') }
AfterAll { Remove-TestRoot }

Describe 'Test-TailscaleAddress' {
    It '<ip> is <want>' -ForEach @(
        @{ ip = '100.64.0.1'; want = $true }, @{ ip = '100.127.255.254'; want = $true }, @{ ip = 'fd7a:115c:a1e0::1'; want = $true }
        @{ ip = '100.128.0.1'; want = $false }, @{ ip = '192.168.1.5'; want = $false }, @{ ip = '127.0.0.1'; want = $false }, @{ ip = 'nope'; want = $false }
    ) { Test-TailscaleAddress $ip | Should -Be $want }
}

Describe 'Get-NetwatchParent' {
    BeforeEach {
        $script:NetwatchPeers = @{}
        Mock Get-TailnetSuffix { 'tail1234.ts.net' }
        Mock Test-LocalAddress { $false }
        $parents = @{ devices = @('Parent-Phone'); logins = @('mum@example.com') }
    }
    It 'lets in a named device' {
        Mock Invoke-TailscaleWhois { @{ name = 'parent-phone.tail1234.ts.net.'.TrimEnd('.'); login = 'dad@example.com' } }
        Get-NetwatchParent '100.100.1.1' $parents | Should -Be 'parent-phone'
    }
    It 'lets in any device of a named login' {
        Mock Invoke-TailscaleWhois { @{ name = 'mums-laptop.tail1234.ts.net'; login = 'Mum@Example.com' } }
        Get-NetwatchParent '100.100.1.2' $parents | Should -Be 'mums-laptop (mum@example.com)'
    }
    It 'refuses <why>' -ForEach @(
        @{ why = 'a device not named, of a login not named'; whois = @{ name = 'kids-tablet.tail1234.ts.net'; login = 'kid@example.com' } }
        @{ why = 'a named device of another tailnet'; whois = @{ name = 'parent-phone.tail9999.ts.net'; login = 'mum@example.com' } }
        @{ why = 'a tagged device, which has no owner'; whois = @{ name = 'server.tail1234.ts.net'; login = 'tagged-devices' } }
        @{ why = 'a device Tailscale does not know'; whois = $null }
    ) {
        Mock Invoke-TailscaleWhois { $whois }
        Get-NetwatchParent '100.100.1.3' $parents | Should -BeNullOrEmpty
    }
    It 'refuses the child''s own computer, even under a parent''s name' {
        Mock Test-LocalAddress { $true }
        Mock Invoke-TailscaleWhois { @{ name = 'parent-phone.tail1234.ts.net'; login = 'mum@example.com' } }
        Get-NetwatchParent '100.100.1.4' $parents | Should -BeNullOrEmpty
    }
    It 'refuses anything outside Tailscale without asking it' {
        Mock Invoke-TailscaleWhois { @{ name = 'parent-phone.tail1234.ts.net' } }
        Get-NetwatchParent '192.168.1.20' $parents | Should -BeNullOrEmpty
        Should -Invoke Invoke-TailscaleWhois -Times 0
    }
    It 'refuses everyone when Tailscale cannot name the tailnet' {
        Mock Get-TailnetSuffix { $null }
        Mock Invoke-TailscaleWhois { @{ name = 'parent-phone.tail1234.ts.net'; login = 'mum@example.com' } }
        Get-NetwatchParent '100.100.1.5' $parents | Should -BeNullOrEmpty
    }
    It 'asks Tailscale again once its answer is old' {
        Mock Invoke-TailscaleWhois { @{ name = 'parent-phone.tail1234.ts.net'; login = '' } }
        $t = [datetime]'2026-12-19 12:00'
        $null = Get-NetwatchParent '100.100.1.6' $parents $t
        $null = Get-NetwatchParent '100.100.1.6' $parents $t.AddSeconds(60)
        Should -Invoke Invoke-TailscaleWhois -Times 1
        $null = Get-NetwatchParent '100.100.1.6' $parents $t.AddSeconds(301)
        Should -Invoke Invoke-TailscaleWhois -Times 2
    }
}

Describe 'Get-NetwatchBindProblem' {
    It 'refuses an address that is not Tailscale''s' {
        Get-NetwatchBindProblem '0.0.0.0' | Should -Match 'not a Tailscale address'
        Get-NetwatchBindProblem '' | Should -Match 'not set'
    }
    It 'refuses a Tailscale address this computer does not have' {
        Mock Test-LocalAddress { $false }
        Get-NetwatchBindProblem '100.64.0.9' | Should -Match 'does not have'
    }
}
