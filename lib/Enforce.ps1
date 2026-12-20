# Carrying a plan out (lib/Policy.ps1), and acting on the child's session. Every call that
# changes the system goes through one of the small functions at the top of this file, which the
# tests replace, so no test touches the registry, the hosts file, DNS or a session.
#
# Netwatch removes only what it set. state/applied.json lists every registry value it wrote,
# whether it changed the hosts file and which DNS it set; a value that leaves the plan is removed
# only if it is in that list, so a policy someone set by hand is never taken away.
#
# Runs as SYSTEM (scripts/install.ps1): the child's account cannot change any of this back.

$script:HostsFile = Join-Path ($env:SystemRoot ?? 'C:\Windows') 'System32\drivers\etc\hosts'
$NetwatchHostsBegin = '# netwatch begin: written by Netwatch, changes here are replaced'
$NetwatchHostsEnd   = '# netwatch end'

# --- The calls that change the system -------------------------------------------------------

function Get-NetwatchRegistryValue([string]$Key, [string]$Name) {
    try { (Get-ItemProperty -LiteralPath $Key -Name $Name -ErrorAction Stop).$Name } catch { $null }
}
function Set-NetwatchRegistryValue([string]$Key, [string]$Name, $Value, [string]$Type) {
    if (-not (Test-Path -LiteralPath $Key)) { New-Item -Path $Key -Force | Out-Null }
    New-ItemProperty -LiteralPath $Key -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}
function Remove-NetwatchRegistryValue([string]$Key, [string]$Name) {
    Remove-ItemProperty -LiteralPath $Key -Name $Name -Force -ErrorAction SilentlyContinue
}
function Test-NetwatchUserHive([string]$Sid) { $Sid -and (Test-Path -LiteralPath "Registry::HKEY_USERS\$Sid") }
function Get-NetwatchDnsServers {
    # The IPv4 DNS servers of each adapter Netwatch manages: physical ones that are up.
    $out = @{}
    foreach ($a in Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -eq 'Up') {
        $out[[string]$a.ifIndex] = @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
    }
    $out
}
function Set-NetwatchDnsServers([string]$IfIndex, [string[]]$Servers) {
    if ($Servers) { Set-DnsClientServerAddress -InterfaceIndex $IfIndex -ServerAddresses $Servers }
    else { Set-DnsClientServerAddress -InterfaceIndex $IfIndex -ResetServerAddresses }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}
function Get-NetwatchSessionList {
    # `quser` as text lines. It exits 1 when nobody is signed in.
    $out = & quser.exe 2>$null
    @($out)
}
function Test-NetwatchSessionLocked([int]$SessionId) {
    # The lock screen is LogonUI running in the session.
    [bool](Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object SessionId -eq $SessionId)
}
function Get-NetwatchSessionProcesses([int]$SessionId) { @(Get-Process -ErrorAction SilentlyContinue | Where-Object SessionId -eq $SessionId) }
function Stop-NetwatchProcess($Process) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
function Send-NetwatchMessage([int]$SessionId, [string]$Text) { & msg.exe $SessionId /TIME:120 $Text 2>$null | Out-Null }
function Invoke-NetwatchSignOut([int]$SessionId) { & logoff.exe $SessionId 2>$null | Out-Null }

# --- Working out and carrying out -----------------------------------------------------------

function Get-NetwatchChildSid([string]$Account) {
    if (-not $Account) { return $null }
    try { ([System.Security.Principal.NTAccount]::new($Account)).Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { $null }
}

function Get-NetwatchRegistryKey($Value, [string]$Sid) {
    # The provider path of a plan value's key, or $null when it is the child's and their hive is not loaded.
    if ($Value.scope -eq 'machine') { return "Registry::HKEY_LOCAL_MACHINE\$($Value.path)" }
    if (Test-NetwatchUserHive $Sid) { return "Registry::HKEY_USERS\$Sid\$($Value.path)" }
    $null
}

function Get-NetwatchHostsText([string]$Current, [string[]]$Sites) {
    # The hosts file with Netwatch's block replaced by one for $Sites (none: no block).
    $lines = @("$Current" -split "`r?`n")
    $keep = [System.Collections.Generic.List[string]]::new()
    $inside = $false
    foreach ($l in $lines) {
        if ($l -eq $NetwatchHostsBegin) { $inside = $true; continue }
        if ($inside -and $l -eq $NetwatchHostsEnd) { $inside = $false; continue }
        if (-not $inside) { $keep.Add($l) }
    }
    while ($keep.Count -and -not $keep[$keep.Count - 1].Trim()) { $keep.RemoveAt($keep.Count - 1) }
    if ($Sites) {
        $keep.Add(''); $keep.Add($NetwatchHostsBegin)
        foreach ($s in $Sites) { $keep.Add("0.0.0.0 $s") }
        $keep.Add($NetwatchHostsEnd)
    }
    ($keep -join "`r`n") + "`r`n"
}

function Invoke-NetwatchPlan($Plan, $Config, [switch]$DryRun) {
    # Brings the computer in line with $Plan. Returns what it changed (or, with -DryRun, would), as text.
    $changes = [System.Collections.Generic.List[string]]::new()
    $appliedFile = Join-Path $script:StateDir 'applied.json'
    $applied = Read-NetwatchJson $appliedFile @{}
    $sid = Get-NetwatchChildSid $Config.child.account
    $was = @($applied.registry | Where-Object { $_ })
    $now = [System.Collections.Generic.List[object]]::new()
    $wanted = @{}

    foreach ($v in $Plan.registry) {
        $id = "$($v.scope)|$($v.path)|$($v.name)".ToLowerInvariant()
        $wanted[$id] = $true
        $key = Get-NetwatchRegistryKey $v $sid
        $record = @{ id = $id; scope = $v.scope; path = $v.path; name = $v.name; sid = ($v.scope -eq 'user') ? $sid : $null }
        if (-not $key) {
            # The child is not signed in: it is put in place when they are. Keep the record of an earlier write.
            $old = $was | Where-Object { $_.id -eq $id } | Select-Object -First 1
            if ($old) { $now.Add($old) }
            continue
        }
        $current = Get-NetwatchRegistryValue $key $v.name
        if ("$current" -ne "$($v.value)") {
            $changes.Add("set $key\$($v.name) = $($v.value)")
            if (-not $DryRun) { Set-NetwatchRegistryValue $key $v.name $v.value $v.type }
        }
        $now.Add($record)
    }
    foreach ($old in $was) {
        if ($wanted[$old.id]) { continue }
        $key = ($old.scope -eq 'machine') ? "Registry::HKEY_LOCAL_MACHINE\$($old.path)" : ((Test-NetwatchUserHive $old.sid) ? "Registry::HKEY_USERS\$($old.sid)\$($old.path)" : $null)
        if (-not $key) { $now.Add($old); continue }                   # removed when the child next signs in
        $changes.Add("remove $key\$($old.name)")
        if (-not $DryRun) { Remove-NetwatchRegistryValue $key $old.name }
    }

    $hostsNow = (Test-Path -LiteralPath $script:HostsFile) ? (Get-Content -LiteralPath $script:HostsFile -Raw) : ''
    $hostsWant = Get-NetwatchHostsText $hostsNow $Plan.sites
    if ($hostsWant.TrimEnd() -ne "$hostsNow".TrimEnd()) {
        $changes.Add("hosts: $(@($Plan.sites).Count) blocked name(s)")
        if (-not $DryRun) { Write-NetwatchFileAtomic $script:HostsFile $hostsWant.TrimEnd("`r", "`n") }
    }

    $dnsWant = @($Plan.dns)
    $dnsSet = @($applied.dns | Where-Object { $_ })
    if ($dnsWant -or $dnsSet) {
        foreach ($entry in (Get-NetwatchDnsServers).GetEnumerator()) {
            $have = @($entry.Value)
            # With no DNS in the plan, only an adapter still on the servers Netwatch set is reset.
            $reset = -not $dnsWant -and $dnsSet -and (($have -join ',') -eq ($dnsSet -join ','))
            if (($dnsWant -and ($have -join ',') -ne ($dnsWant -join ',')) -or $reset) {
                $changes.Add("dns of adapter $($entry.Key): $($dnsWant ? ($dnsWant -join ', ') : 'back to automatic')")
                if (-not $DryRun) { Set-NetwatchDnsServers $entry.Key $dnsWant }
            }
        }
    }

    if (-not $DryRun) { Save-NetwatchJson $appliedFile @{ registry = @($now); dns = $dnsWant; level = $Plan.level } }
    @($changes)
}

function Get-NetwatchChildSession([string]$Account) {
    # The child's session as @{ id; state ('Active' or 'Disc'); locked }, or $null when they are not signed in.
    if (-not $Account) { return $null }
    $user = ($Account -split '\\')[-1]
    foreach ($line in Get-NetwatchSessionList | Select-Object -Skip 1) {
        # USERNAME  SESSIONNAME  ID  STATE  ...; a disconnected session has no session name.
        if ($line -match '^\s*>?(\S+)\s+(?:(\S+)\s+)?(\d+)\s+(Active|Disc)\b' -and $Matches[1] -eq $user) {
            $id = [int]$Matches[3]
            return @{ id = $id; state = $Matches[4]; locked = ($Matches[4] -eq 'Active') -and (Test-NetwatchSessionLocked $id) }
        }
    }
    $null
}

function Stop-NetwatchBlockedApps([int]$SessionId, [string[]]$Apps) {
    # Stops the blocked programs running in the child's session. Returns their names.
    if (-not $Apps) { return @() }
    $stopped = foreach ($p in Get-NetwatchSessionProcesses $SessionId) {
        if ("$($p.Name).exe".ToLowerInvariant() -in $Apps) { Stop-NetwatchProcess $p; "$($p.Name).exe" }
    }
    @($stopped | Sort-Object -Unique)
}
