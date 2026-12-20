# Who may use the control page: a parent's device on the tailnet, and nothing else. This follows
# HERA's lib/WebApp.ps1, with one difference that matters here: HERA lets the computer it runs on
# in, and Netwatch never does, because the child is the one sitting at it.
#
#   - the page is served only on this computer's Tailscale address (Get-NetwatchBindProblem);
#   - each connection's other end must be a Tailscale address that the local Tailscale daemon
#     names as a device of this tailnet (`tailscale whois`), under this tailnet's own name, so not
#     a device another tailnet shared in;
#   - and that device must be named in parents.devices, or its owner's login in parents.logins.
#     A device tagged in the tailnet has no owner login, so it must be named by device.
# There is no password to guess or share: Tailscale vouches for the device. Anything else is
# closed without an answer. If Tailscale cannot be asked, nobody is let in.

$NetwatchPeerSeconds = 300            # how long a device Tailscale has vouched for is taken as known
$script:NetwatchPeers = @{}

function Test-TailscaleAddress($Ip) {
    # 100.64.0.0/10 or fd7a:115c:a1e0::/48. Other networks use the first range too, so this alone
    # does not make a device one of the tailnet's.
    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse([string]$Ip, [ref]$addr)) { return $false }
    if ($addr.IsIPv4MappedToIPv6) { $addr = $addr.MapToIPv4() }
    $b = $addr.GetAddressBytes()
    if ($b.Length -eq 4) { return ($b[0] -eq 100 -and ($b[1] -band 0xC0) -eq 64) }
    ($b[0] -eq 0xfd -and $b[1] -eq 0x7a -and $b[2] -eq 0x11 -and $b[3] -eq 0x5c -and $b[4] -eq 0xa1 -and $b[5] -eq 0xe0)
}

function Get-NetwatchBindProblem([string]$Address) {
    # $null when the control page may be served on $Address; otherwise why not.
    if (-not $Address) { return 'server.address is not set in config.local.json' }
    if (-not (Test-TailscaleAddress $Address)) { return "$Address is not a Tailscale address (100.64.0.0/10)" }
    if (-not (Test-LocalAddress ([System.Net.IPAddress]::Parse($Address)))) { return "this computer does not have the address $Address (is Tailscale connected?)" }
    $null
}

function Invoke-TailscaleWhois([string]$Ip) {
    # @{ name = '<device>.<tailnet>.ts.net'; login = '<owner login or tagged-devices>' }, or $null.
    $exe = Find-NetwatchTailscale
    if (-not $exe) { return $null }
    try {
        $out = & $exe whois --json $Ip 2>$null | Out-String
        if ($LASTEXITCODE -ne 0) { return $null }
        $w = $out | ConvertFrom-Json
        @{ name = ([string]$w.Node.Name).TrimEnd('.'); login = [string]$w.UserProfile.LoginName }
    } catch { $null }
}

function Get-TailnetSuffix {
    # This tailnet's own name suffix ("tailxxxx.ts.net"), or $null.
    $exe = Find-NetwatchTailscale
    if (-not $exe) { return $null }
    try {
        $out = & $exe status --json --peers=false 2>$null | Out-String
        if ($LASTEXITCODE -ne 0) { return $null }
        $s = [string]($out | ConvertFrom-Json).MagicDNSSuffix
        $s ? $s.Trim('.').ToLowerInvariant() : $null
    } catch { $null }
}

function Get-NetwatchParent($Ip, $Parents, [datetime]$Now = (Get-Date)) {
    # Who is at $Ip, as "<device>" or "<device> (<login>)", when they may use the control page;
    # otherwise $null. Fail-closed throughout.
    if (-not (Test-TailscaleAddress $Ip)) { return $null }
    $addr = $null
    if ([System.Net.IPAddress]::TryParse([string]$Ip, [ref]$addr) -and (Test-LocalAddress $addr)) { return $null }   # the child's own computer
    $key = [string]$Ip
    $seen = $script:NetwatchPeers[$key]
    if (-not $seen -or ($Now - $seen.at).TotalSeconds -ge $NetwatchPeerSeconds) {
        $script:NetwatchPeers.Remove($key)
        $w = Invoke-TailscaleWhois $key
        if (-not $w -or -not $w.name) { return $null }
        $name = $w.name.ToLowerInvariant()
        $suffix = Get-TailnetSuffix
        if (-not $suffix -or -not $name.EndsWith(".$suffix")) { return $null }
        if ($script:NetwatchPeers.Count -gt 200) { $script:NetwatchPeers.Clear() }
        $seen = @{ at = $Now; device = $name.Substring(0, $name.Length - $suffix.Length - 1); login = "$($w.login)".ToLowerInvariant() }
        $script:NetwatchPeers[$key] = $seen
    }
    $devices = @($Parents.devices | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ })
    $logins = @($Parents.logins | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ })
    if ($seen.device -in $devices) { return $seen.device }
    if ($seen.login -and $seen.login -ne 'tagged-devices' -and $seen.login -in $logins) { return "$($seen.device) ($($seen.login))" }
    $null
}
