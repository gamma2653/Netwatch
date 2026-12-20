#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# lib/WebApp.ps1: requests, the form token, actions and the page. No socket is opened.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestEnv.ps1')
    function New-TestStream([string]$Text) { [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($Text)) }
    function New-TestPost([string]$Body, [hashtable]$Headers = @{ host = '100.64.0.1:2590' }) { @{ method = 'POST'; path = '/do'; headers = $Headers; body = $Body } }
}
AfterAll { Remove-TestRoot }

Describe 'Read-NetwatchRequest' {
    It 'reads a GET' {
        $r = Read-NetwatchRequest (New-TestStream "GET / HTTP/1.1`r`nHost: x`r`n`r`n")
        $r.method | Should -Be 'GET'; $r.path | Should -Be '/'; $r.headers.host | Should -Be 'x'
    }
    It 'reads a POST body' {
        $r = Read-NetwatchRequest (New-TestStream "POST /do HTTP/1.1`r`nContent-Length: 7`r`n`r`ndo=lock")
        $r.body | Should -Be 'do=lock'
    }
    It 'refuses <why>' -ForEach @(
        @{ why = 'a body too large'; text = "POST /do HTTP/1.1`r`nContent-Length: 999999`r`n`r`n" }
        @{ why = 'a length that is not a number'; text = "POST /do HTTP/1.1`r`nContent-Length: lots`r`n`r`n" }
        @{ why = 'a method it does not serve'; text = "DELETE / HTTP/1.1`r`n`r`n" }
        @{ why = 'a request cut short'; text = "POST /do HTTP/1.1`r`nContent-Length: 50`r`n`r`nshort" }
    ) { Read-NetwatchRequest (New-TestStream $text) -TimeoutMs 500 | Should -BeNullOrEmpty }
}

Describe 'Test-NetwatchPost' {
    It 'takes the form token from this page' {
        Test-NetwatchPost (New-TestPost "do=signout&token=$NetwatchFormToken") | Should -BeTrue
        Test-NetwatchPost (New-TestPost "do=signout&token=$NetwatchFormToken" @{ host = 'h:1'; origin = 'http://h:1' }) | Should -BeTrue
    }
    It 'refuses a wrong token, no token, or another page''s post' {
        Test-NetwatchPost (New-TestPost 'do=signout&token=nope') | Should -BeFalse
        Test-NetwatchPost (New-TestPost 'do=signout') | Should -BeFalse
        Test-NetwatchPost (New-TestPost "do=signout&token=$NetwatchFormToken" @{ host = 'h:1'; origin = 'http://evil.example' }) | Should -BeFalse
        Test-NetwatchPost (New-TestPost "do=signout&token=$NetwatchFormToken" @{ host = 'h:1'; origin = 'null' }) | Should -BeFalse
    }
}

Describe 'Invoke-NetwatchRequest' {
    BeforeEach {
        Reset-TestState
        Mock Invoke-NetwatchTick { }
        Mock Get-NetwatchChildSession { @{ id = 4; state = 'Active' } }
        Mock Invoke-NetwatchSignOut { }
        $config = New-TestConfig
    }
    It 'sets a level for a while' {
        $r = Invoke-NetwatchRequest (New-TestPost "do=level&level=teen&until=2h&token=$NetwatchFormToken") 'parent-phone' $config
        $r.code | Should -Be 303
        (Get-NetwatchLevelChoice).level | Should -Be 'teen'
        @(Get-NetwatchAudit)[-1].who | Should -Be 'parent-phone'
        Should -Invoke Invoke-NetwatchTick -Times 1
    }
    It 'gives more time' {
        $null = Invoke-NetwatchRequest (New-TestPost "do=extend&minutes=30&token=$NetwatchFormToken") 'parent-phone' $config
        (Get-NetwatchUsage).bonus | Should -Be 30
    }
    It 'switches idle mode on for a while, and off' {
        $null = Invoke-NetwatchRequest (New-TestPost "do=idle&until=2h&token=$NetwatchFormToken") 'parent-phone' $config
        (Get-NetwatchIdle).by | Should -Be 'parent-phone'
        (Invoke-NetwatchRequest @{ method = 'GET'; path = '/'; headers = @{} } 'parent-phone' $config).body | Should -Match 'Resume now'
        $null = Invoke-NetwatchRequest (New-TestPost "do=resume&token=$NetwatchFormToken") 'parent-phone' $config
        Get-NetwatchIdle | Should -BeNullOrEmpty
        (Invoke-NetwatchRequest @{ method = 'GET'; path = '/'; headers = @{} } 'parent-phone' $config).body | Should -Match 'lift every restriction'
    }
    It 'signs the child out' {
        $null = Invoke-NetwatchRequest (New-TestPost "do=signout&token=$NetwatchFormToken") 'parent-phone' $config
        Should -Invoke Invoke-NetwatchSignOut -Times 1 -ParameterFilter { $SessionId -eq 4 }
    }
    It 'says why when an action cannot be done' {
        $r = Invoke-NetwatchRequest (New-TestPost "do=level&level=nope&token=$NetwatchFormToken") 'parent-phone' $config
        [System.Net.WebUtility]::UrlDecode($r.headers.Location) | Should -Match 'Not done: There is no level'
    }
    It 'acts on nothing without the token' {
        (Invoke-NetwatchRequest (New-TestPost 'do=level&level=open') 'parent-phone' $config).code | Should -Be 403
        Get-NetwatchLevelChoice | Should -BeNullOrEmpty
    }
    It 'serves the page, with what it shows escaped' {
        Save-NetwatchJson (Join-Path $StateDir 'status.json') @{ level = 'young'; used = 12; left = 48; session = '<b>x</b>'; at = (Get-Date).ToString('o') }
        $r = Invoke-NetwatchRequest @{ method = 'GET'; path = '/?note=Hi%20%3Cthere%3E'; headers = @{} } 'parent-phone' $config
        $r.code | Should -Be 200
        $r.body | Should -Match '12 min used, 48 min left'
        $r.body | Should -Match '&lt;b&gt;x&lt;/b&gt;'
        $r.body | Should -Match 'Hi &lt;there&gt;'
        $r.body | Should -Match "value=$NetwatchFormToken"
        $r.body | Should -Not -Match '<script'
    }
    It 'answers 404 to anything else' {
        (Invoke-NetwatchRequest @{ method = 'GET'; path = '/admin'; headers = @{} } 'p' $config).code | Should -Be 404
        (Invoke-NetwatchRequest @{ method = 'GET'; path = '/do'; headers = @{} } 'p' $config).code | Should -Be 404
    }
}
