#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# setup.ps1's helpers: what it works out on its own, so that it asks only when it must.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'setup.ps1')
    $ErrorActionPreference = 'Continue'
}

Describe 'What setup copies' {
    It 'is what an update replaces (lib/Update.ps1)' {
        . (Join-Path (Split-Path $PSScriptRoot -Parent) 'lib\Update.ps1')
        $Shipped | Should -Be $NetwatchShipped
    }
}

Describe 'Split-SetupList' {
    It 'reads "a,b" as -File passes it, and separate values' {
        Split-SetupList @('phone, laptop') | Should -Be @('phone', 'laptop')
        Split-SetupList @('phone', 'laptop;tablet') | Should -Be @('phone', 'laptop', 'tablet')
        Split-SetupList @() | Should -BeNullOrEmpty
    }
}

Describe 'Select-SetupChildCandidates' {
    It 'keeps enabled standard users and leaves out administrators and Windows'' own accounts' {
        $users = @(
            [pscustomobject]@{ Name = 'Administrator'; Enabled = $false; SID = 'S-1-5-21-1-2-3-500' }
            [pscustomobject]@{ Name = 'WDAGUtilityAccount'; Enabled = $true; SID = 'S-1-5-21-1-2-3-504' }
            [pscustomobject]@{ Name = 'parent'; Enabled = $true; SID = 'S-1-5-21-1-2-3-1001' }
            [pscustomobject]@{ Name = 'kid'; Enabled = $true; SID = 'S-1-5-21-1-2-3-1002' }
            [pscustomobject]@{ Name = 'old'; Enabled = $false; SID = 'S-1-5-21-1-2-3-1003' }
        )
        Select-SetupChildCandidates $users @('parent', 'Administrator') | Should -Be @('kid')
    }
}

Describe 'ConvertFrom-SetupTailscaleStatus' {
    It 'names the peers under this tailnet, with their owners, and finds this computer''s address' {
        $status = @'
{ "BackendState": "Running", "MagicDNSSuffix": "tail1234.ts.net",
  "Self": { "TailscaleIPs": ["fd7a:115c:a1e0::1", "100.64.0.5"] },
  "User": { "11": { "LoginName": "mum@example.com" } },
  "Peer": {
    "k1": { "DNSName": "parent-phone.tail1234.ts.net.", "HostName": "Pixel", "UserID": 11, "OS": "android" },
    "k2": { "DNSName": "nas.tail1234.ts.net.", "HostName": "nas", "UserID": 99, "OS": "linux", "Tags": ["tag:server"] }
  } }
'@ | ConvertFrom-Json
        $r = ConvertFrom-SetupTailscaleStatus $status
        $r.running | Should -BeTrue
        $r.self | Should -Be '100.64.0.5'
        $r.peers[0].name | Should -Be 'nas'; $r.peers[0].login | Should -Be 'tagged-devices'
        $r.peers[1].name | Should -Be 'parent-phone'; $r.peers[1].login | Should -Be 'mum@example.com'
    }
    It 'is not running when Tailscale needs a sign-in' {
        (ConvertFrom-SetupTailscaleStatus ('{ "BackendState": "NeedsLogin" }' | ConvertFrom-Json)).running | Should -BeFalse
    }
}

Describe 'Resolve-SetupPicks' {
    BeforeAll { $peers = @(@{ name = 'laptop' }, @{ name = 'parent-phone' }) }
    It 'takes numbers and names' {
        Resolve-SetupPicks '2, laptop' $peers | Should -Be @('parent-phone', 'laptop')
        Resolve-SetupPicks '1,1' $peers | Should -Be @('laptop')
    }
    It 'stops on a pick that is not listed' {
        { Resolve-SetupPicks '3' $peers } | Should -Throw '*not one of the devices*'
        { Resolve-SetupPicks 'tv' $peers } | Should -Throw '*not one of the devices*'
    }
}

Describe 'Read-SetupChoice' {
    It 'stops and names what to pass when it cannot ask' {
        $NonInteractive = $true
        { Read-SetupChoice 'Which?' 'pass -ChildAccount' } | Should -Throw '*pass -ChildAccount*'
    }
}
