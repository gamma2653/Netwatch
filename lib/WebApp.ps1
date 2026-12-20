# The control page: `netwatch.ps1 serve`, run at startup as SYSTEM (scripts/install.ps1). It shows
# the level, today's screen time and the recent changes, and has buttons to change the level (for
# a while or until changed), give more time, sign the child out, and switch idle mode (lib/Idle.ps1)
# on and off. Who may use it: lib/Tailnet.ps1.
#
# A button posts a form to /do. A post must carry the form token, which is new with every start
# of the server, and, when the browser names an Origin, come from this page. No scripts: plain
# HTML forms under a Content-Security-Policy that allows no script at all.
#
# The server is single-threaded and reads one request at a time, with a limit on its size and on
# how long it may take to arrive. After an action it runs a tick at once, so a change shows on
# the child's computer now, not at the next minute.

$script:NetwatchFormToken = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(24))

function Read-NetwatchRequest($Stream, [int]$MaxHead = 8192, [int]$MaxBody = 4096, [int]$TimeoutMs = 5000) {
    # @{ method; path; headers; body } or $null when the request is malformed, too large or too slow.
    $buf = [byte[]]::new($MaxHead + $MaxBody)
    $n = 0; $need = -1; $headEnd = -1
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    while ($need -lt 0 -or $n -lt $need) {
        if ($headEnd -lt 0) {
            $text = [System.Text.Encoding]::Latin1.GetString($buf, 0, [Math]::Min($n, $MaxHead))
            $headEnd = $text.IndexOf("`r`n`r`n")
            if ($headEnd -ge 0) {
                $len = 0
                if ($text.Substring(0, $headEnd) -match '(?im)^content-length:[ \t]*(\d{1,6})[ \t]*$') { $len = [int]$Matches[1] }
                elseif ($text.Substring(0, $headEnd) -match '(?im)^content-length:') { return $null }
                if ($len -gt $MaxBody) { return $null }
                $need = $headEnd + 4 + $len
                continue
            } elseif ($n -ge $MaxHead) { return $null }
        }
        $left = $TimeoutMs - [int]$clock.ElapsedMilliseconds
        if ($left -le 0) { return $null }
        if ($Stream.CanTimeout) { $Stream.ReadTimeout = $left }
        try { $read = $Stream.Read($buf, $n, $buf.Length - $n) } catch { return $null }
        if ($read -le 0) { return $null }
        $n += $read
    }
    $head = [System.Text.Encoding]::Latin1.GetString($buf, 0, $headEnd) -split "`r`n"
    if ($head[0] -notmatch '^(GET|POST) (/[^ ]*) HTTP/1\.[01]$') { return $null }
    $method = $Matches[1]; $path = $Matches[2]
    $headers = @{}
    foreach ($h in $head | Select-Object -Skip 1) { if ($h -match '^([^:]+):\s*(.*)$') { $headers[$Matches[1].ToLowerInvariant()] = $Matches[2] } }
    @{ method = $method; path = $path; headers = $headers; body = [System.Text.Encoding]::UTF8.GetString($buf, $headEnd + 4, $need - $headEnd - 4) }
}

function ConvertFrom-NetwatchForm([string]$Text) {
    $map = @{}
    foreach ($pair in ("$Text" -split '&')) {
        if (-not $pair) { continue }
        $k, $v = $pair -split '=', 2
        $k = [System.Net.WebUtility]::UrlDecode($k)
        if (-not $map.Contains($k)) { $map[$k] = [System.Net.WebUtility]::UrlDecode("$v") }
    }
    $map
}

function Test-NetwatchPost($Request) {
    # Whether a POST may be acted on: the form token, and an Origin, if any, that is this page.
    $form = ConvertFrom-NetwatchForm $Request.body
    if ($form.token -ne $script:NetwatchFormToken) { return $false }
    $origin = $Request.headers['origin']
    if ($origin -and $origin -ne "http://$($Request.headers['host'])") { return $false }
    $true
}

function Invoke-NetwatchAction($Form, [string]$Who, $Config, [datetime]$Now = (Get-Date)) {
    # Does what a button asked. Returns a line for the page, or throws with why not.
    switch ($Form.do) {
        'level' {
            $until = ConvertTo-NetwatchUntil $Form.until $Now
            Set-NetwatchLevelChoice $Form.level $until $Who (Get-NetwatchLevels) $Now
            "Level set to $($Form.level)."
        }
        'extend' {
            Add-NetwatchExtension ([int]$Form.minutes) $Who $Now
            "$($Form.minutes) more minutes given."
        }
        'idle' {
            Set-NetwatchIdle (ConvertTo-NetwatchUntil $Form.until $Now) $Who $Now
            'Idle: every restriction is lifted.'
        }
        'resume' {
            Clear-NetwatchIdle $Who $Now
            'Resumed: the level applies again.'
        }
        'signout' {
            $s = Get-NetwatchChildSession $Config.child.account
            Add-NetwatchAudit $Who 'sign out' ($s ? "session $($s.id)" : 'nobody was signed in') $Now
            if ($s) { Invoke-NetwatchSignOut $s.id }
            $s ? 'Signed out.' : 'Nobody was signed in.'
        }
        default { throw "Unknown action '$($Form.do)'." }
    }
}

function ConvertTo-NetwatchHtml([string]$Text) { [System.Net.WebUtility]::HtmlEncode($Text) }

function Get-NetwatchPage([string]$Who, $Config, [string]$Note = '') {
    $h = { param($t) ConvertTo-NetwatchHtml $t }
    $status = Read-NetwatchJson (Join-Path $script:StateDir 'status.json') @{}
    $choice = Get-NetwatchLevelChoice
    $levels = Get-NetwatchLevels
    $token = $script:NetwatchFormToken
    $form = { param($fields, $label) "<form method=post action=/do><input type=hidden name=token value=$token>$fields<button>$(& $h $label)</button></form>" }
    $left = ($null -eq $status.left) ? 'no limit' : "$($status.left) min"
    $idle = Get-NetwatchIdle
    $idleBlock = $idle `
        ? "<p class=idle><b>Idle:</b> every restriction is lifted $(& $h ($idle.until ? 'until ' + ([datetime]$idle.until).ToString('ddd HH:mm') : 'until resumed')). $(& $form '<input type=hidden name=do value=resume>' 'Resume now')</p>" `
        : "<p>$(& $form "<input type=hidden name=do value=idle><input name=until placeholder='until (blank: resume by hand)' size=22>" 'Idle: lift every restriction')</p>"
    $until = $choice ? ($choice.until ? ' until ' + ([datetime]$choice.until).ToString('ddd HH:mm') : ' until changed') : ' (default)'

    $levelRows = foreach ($l in $levels.Values) {
        $fields = "<input type=hidden name=do value=level><input type=hidden name=level value=$(& $h $l.name)><input name=until placeholder='2h, 21:00, tomorrow' size=14>"
        "<tr><td><b>$(& $h $l.name)</b><br><small>$(& $h $l.description)</small></td><td>$(& $form $fields 'Set')</td></tr>"
    }
    $extend = foreach ($m in 15, 30, 60) { & $form "<input type=hidden name=do value=extend><input type=hidden name=minutes value=$m>" "+$m min" }
    $audit = foreach ($a in @(Get-NetwatchAudit 15) | Select-Object -Last 15 | Sort-Object { $_.at } -Descending) {
        "<li>$(& $h ([datetime]$a.at).ToString('ddd HH:mm')) <b>$(& $h $a.who)</b> $(& $h $a.action) $(& $h $a.detail)</li>"
    }
    @"
<!doctype html><html><head><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>Netwatch</title><style>
body{font:16px system-ui,sans-serif;margin:0 auto;max-width:40em;padding:1em;color:#222}
table{border-collapse:collapse;width:100%}td{padding:.4em;border-top:1px solid #ddd;vertical-align:top}
form{display:inline-block;margin:.15em}button{font:inherit;padding:.3em .8em}.note{background:#eef6ee;padding:.5em}
small{color:#666}.idle{background:#fff4d6;padding:.5em}
</style></head><body>
<h1>Netwatch</h1>
$($Note ? "<p class=note>$(& $h $Note)</p>" : '')
<p>Level <b>$(& $h $status.level)</b>$(& $h $until)<br>
Today: $(& $h $status.used) min used, $(& $h $left) left. The child is $(& $h $status.session).<br>
<small>Checked $(& $h ($status.at ? ([datetime]$status.at).ToString('HH:mm:ss') : 'never')). You are $(& $h $Who).</small></p>
$idleBlock
<p>$($extend -join '') $(& $form '<input type=hidden name=do value=signout>' 'Sign out now')
$(& $form '<input type=hidden name=do value=level><input type=hidden name=level value=default>' 'Back to default')</p>
<h2>Levels</h2><table>$($levelRows -join '')</table>
<h2>Recent changes</h2><ul>$($audit -join '')</ul>
</body></html>
"@
}

function Send-NetwatchResponse($Stream, [int]$Code, [string]$Body = '', [hashtable]$Headers = @{}) {
    $reason = @{ 200 = 'OK'; 303 = 'See Other'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found' }[$Code]
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $head = "HTTP/1.1 $Code $reason`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n" +
        "Cache-Control: no-store`r`nReferrer-Policy: same-origin`r`nX-Frame-Options: DENY`r`n" +
        "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'`r`n"
    foreach ($k in $Headers.Keys) { $head += "${k}: $($Headers[$k])`r`n" }
    $all = [System.Text.Encoding]::Latin1.GetBytes("$head`r`n") + $bytes
    $Stream.Write($all, 0, $all.Length)
}

function Invoke-NetwatchRequest($Request, [string]$Who, $Config) {
    # @{ code; body; headers } for one request from a parent.
    if ($Request.method -eq 'GET' -and $Request.path -match '^/(\?note=([^&]*))?$') {
        return @{ code = 200; body = (Get-NetwatchPage $Who $Config ([System.Net.WebUtility]::UrlDecode("$($Matches[2])"))) }
    }
    if ($Request.method -eq 'POST' -and $Request.path -eq '/do') {
        if (-not (Test-NetwatchPost $Request)) { return @{ code = 403; body = 'Refused: reload the page and try again.' } }
        $note = try {
            Invoke-NetwatchLocked { $n = Invoke-NetwatchAction (ConvertFrom-NetwatchForm $Request.body) $Who $Config; $null = Invoke-NetwatchTick $Config; $n }
        } catch { "Not done: $($_.Exception.Message)" }
        return @{ code = 303; headers = @{ Location = '/?note=' + [System.Net.WebUtility]::UrlEncode($note) } }
    }
    @{ code = 404; body = 'Not found' }
}

function Start-NetwatchServer($Config) {
    $problem = Get-NetwatchBindProblem $Config.server.address
    if ($problem) { throw "The control page is not served: $problem." }
    if (-not @($Config.parents.devices).Count -and -not @($Config.parents.logins).Count) {
        throw 'The control page is not served: name a parent device or login in parents (config.local.json).'
    }
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse($Config.server.address), [int]$Config.server.port)
    $listener.Start()
    Write-Log "Control page on http://$($Config.server.address):$($Config.server.port)/ for $(@(@($Config.parents.devices) + @($Config.parents.logins)) -join ', ')"
    try {
        while ($true) {
            $client = $listener.AcceptTcpClient()
            try {
                $ip = ([System.Net.IPEndPoint]$client.Client.RemoteEndPoint).Address
                $who = Get-NetwatchParent $ip $Config.parents
                if (-not $who) { continue }                           # closed without an answer
                $stream = $client.GetStream()
                $req = Read-NetwatchRequest $stream
                if (-not $req) { Send-NetwatchResponse $stream 400 'Bad request'; continue }
                $res = Invoke-NetwatchRequest $req $who $Config
                Send-NetwatchResponse $stream $res.code ([string]$res.body) ($res.headers ?? @{})
            } catch { Write-Log "control page: $_" 'error' }
            finally { $client.Dispose() }
        }
    } finally { $listener.Stop() }
}
