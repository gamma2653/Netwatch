#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/Update.ps1, against a fake GitHub that serves a zip made here. Nothing is downloaded.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestEnv.ps1')
    $script:Sha1 = 'a' * 40
    $script:Sha2 = 'b' * 40
    $script:Head = $Sha2
    function New-TestZip([string]$Marker) {
        # A zip shaped as GitHub's: one folder <owner>-<repo>-<sha> holding the repository.
        $src = Join-Path $Root "zipsrc-$([guid]::NewGuid().ToString('n').Substring(0, 6))"
        $top = Join-Path $src 'gamma2653-Netwatch-bbbbbbb'
        New-Item -ItemType Directory -Force (Join-Path $top 'lib'), (Join-Path $top 'levels'), (Join-Path $top 'scripts') | Out-Null
        Set-Content (Join-Path $top 'netwatch.ps1') "# $Marker"
        Set-Content (Join-Path $top 'lib\New.ps1') "# $Marker"
        Set-Content (Join-Path $top 'levels\young.json') '{}'
        $zip = "$src.zip"
        Compress-Archive -Path (Join-Path $src '*') -DestinationPath $zip -Force
        $zip
    }
    function Set-TestInstall {
        # An installed Netwatch in $Root: the shipped files, plus the computer's own.
        foreach ($d in 'lib', 'scripts') { New-Item -ItemType Directory -Force (Join-Path $Root $d) | Out-Null }
        Set-Content (Join-Path $Root 'netwatch.ps1') '# old'
        Set-Content (Join-Path $Root 'lib\Old.ps1') '# old'
        Set-Content (Join-Path $Root 'config.local.json') '{ "child": { "account": "kid" } }'
        New-Item -ItemType Directory -Force (Join-Path $Root 'levels.local') | Out-Null
        Set-Content (Join-Path $Root 'levels.local\mine.json') '{}'
    }
}
AfterAll { Remove-TestRoot }

Describe 'Invoke-NetwatchUpdate' {
    BeforeEach {
        Reset-TestState
        Set-TestInstall
        $script:Zip = New-TestZip 'new'
        Mock Invoke-NetwatchGitHub {
            if ($OutFile) { Copy-Item $script:Zip $OutFile; return }
            $script:Head
        }
        Mock Test-NetwatchStagedVersion { $true }
        Mock Restart-NetwatchControlPage { }
        $config = New-TestConfig @{ update = @{ token = 'tok' } }
        $now = [datetime]'2026-12-19 12:00'
    }
    It 'puts a new version in place, drops what it no longer ships, and keeps the computer''s own files' {
        Invoke-NetwatchUpdate $config -Force -Now $now | Should -Be "Updated to bbbbbbb."
        Get-Content (Join-Path $Root 'netwatch.ps1') | Should -Be '# new'
        Test-Path (Join-Path $Root 'lib\New.ps1') | Should -BeTrue
        Test-Path (Join-Path $Root 'lib\Old.ps1') | Should -BeFalse
        Test-Path (Join-Path $Root 'config.local.json') | Should -BeTrue
        Test-Path (Join-Path $Root 'levels.local\mine.json') | Should -BeTrue
        (Get-NetwatchUpdateState).installed | Should -Be $Sha2
        Get-Content (Join-Path $StateDir 'update\previous\netwatch.ps1') | Should -Be '# old'
        Should -Invoke Restart-NetwatchControlPage -Times 1
        @(Get-NetwatchAudit)[-1].action | Should -Be 'update'
    }
    It 'sends the token, and loads the new version with this computer''s config before using it' {
        # The staged folder is cleaned up afterwards: what it held is noted when it is loaded.
        Mock Test-NetwatchStagedVersion { $script:HadConfig = Test-Path (Join-Path $Dir 'config.local.json'); $script:HadLocal = Test-Path (Join-Path $Dir 'levels.local\mine.json'); $true }
        $null = Invoke-NetwatchUpdate $config -Force -Now $now
        Should -Invoke Invoke-NetwatchGitHub -ParameterFilter { $Token -eq 'tok' }
        $script:HadConfig | Should -BeTrue
        $script:HadLocal | Should -BeTrue
    }
    It 'does nothing when already on the newest commit' {
        Set-NetwatchUpdateState @{ installed = $Sha2 }
        Invoke-NetwatchUpdate $config -Force -Now $now | Should -Be 'Up to date (bbbbbbb).'
        Should -Invoke Invoke-NetwatchGitHub -Times 1                     # only the check
    }
    It 'rejects a version that does not load, keeps the old one, and does not try it again' {
        Mock Test-NetwatchStagedVersion { $false }
        Invoke-NetwatchUpdate $config -Force -Now $now | Should -Match 'rejected'
        Get-Content (Join-Path $Root 'netwatch.ps1') | Should -Be '# old'
        Invoke-NetwatchUpdate $config -Force -Now $now.AddMinutes(20) | Should -Match 'not tried again'
        Should -Invoke Test-NetwatchStagedVersion -Times 1
    }
    It 'tries the next commit after a rejected one' {
        Set-NetwatchUpdateState @{ rejected = @($Sha1) }
        $script:Head = $Sha1
        Invoke-NetwatchUpdate $config -Force -Now $now | Should -Match 'not tried again'
        $script:Head = $Sha2
        Invoke-NetwatchUpdate $config -Force -Now $now | Should -Be 'Updated to bbbbbbb.'
    }
    It 'checks only when everyMinutes have passed, unless forced' {
        Set-NetwatchUpdateState @{ installed = $Sha2; checkedAt = $now.ToString('o') }
        Invoke-NetwatchUpdate $config -Now $now.AddMinutes(14) | Should -BeNullOrEmpty
        Invoke-NetwatchUpdate $config -Now $now.AddMinutes(15) | Should -Match 'Up to date'
    }
    It 'says why when GitHub cannot be asked, and keeps the old version' {
        Mock Invoke-NetwatchGitHub { throw 'Not Found' }
        Invoke-NetwatchUpdate (New-TestConfig) -Force -Now $now | Should -Match 'no update.token'
        (Get-NetwatchUpdateState).lastError | Should -Match 'Not Found'
        Get-Content (Join-Path $Root 'netwatch.ps1') | Should -Be '# old'
    }
    It 'refuses a download that is not Netwatch' {
        $script:Zip = Join-Path $Root 'empty.zip'
        $e = Join-Path $Root 'emptysrc'; New-Item -ItemType Directory -Force (Join-Path $e 'x') | Out-Null; Set-Content (Join-Path $e 'x\readme') 'x'
        Compress-Archive -Path (Join-Path $e '*') -DestinationPath $script:Zip -Force
        Invoke-NetwatchUpdate $config -Force -Now $now | Should -Match 'has no netwatch.ps1'
        Get-Content (Join-Path $Root 'netwatch.ps1') | Should -Be '# old'
    }
    It 'changes nothing with -DryRun' {
        Invoke-NetwatchUpdate $config -Force -DryRun -Now $now | Should -Be 'Would update to bbbbbbb.'
        Test-Path (Get-NetwatchUpdateFile) | Should -BeFalse
    }
    It 'does nothing when turned off' {
        Invoke-NetwatchUpdate (New-TestConfig @{ update = @{ enabled = $false } }) -Force | Should -Match 'off'
        Should -Invoke Invoke-NetwatchGitHub -Times 0
    }
}
