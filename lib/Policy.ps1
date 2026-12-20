# What a level means for the computer, as a plan: the registry values to hold, the programs to
# stop, the sites to block and the DNS servers to use. This file only works the plan out; it
# changes nothing (lib/Enforce.ps1 carries it out), so it is tested without touching the system.
#
# Each policy in the catalog is a set of registry values, in one of two scopes:
#   machine   HKLM, so every account on the computer gets it (the browser policies: a browser
#             reads them from there). A parent using the same computer gets them too.
#   user      the child's own hive, HKEY_USERS\<the child's SID>, held only while it is loaded
#             (the child is signed in), which is when it matters. The tick puts back any of
#             these the child has found a way to remove.
# A policy may also stop programs ("apps"), which is how no-powershell works.
#
# Values are the documented Windows, Edge and Chrome policies. Check a new one against its
# documentation before adding it; a wrong name does nothing, silently.

$NetwatchExplorer = 'Software\Microsoft\Windows\CurrentVersion\Policies\Explorer'
$NetwatchSystem   = 'Software\Microsoft\Windows\CurrentVersion\Policies\System'
$NetwatchEdge     = 'SOFTWARE\Policies\Microsoft\Edge'
$NetwatchChrome   = 'SOFTWARE\Policies\Google\Chrome'

function New-NetwatchValue([string]$Scope, [string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    [pscustomobject]@{ scope = $Scope; path = $Path; name = $Name; value = $Value; type = $Type }
}

function Get-NetwatchPolicyCatalog {
    $both = { param($name, $value, $type = 'DWord') (New-NetwatchValue machine $NetwatchEdge $name $value $type), (New-NetwatchValue machine $NetwatchChrome $name $value $type) }
    [ordered]@{
        'no-task-manager'      = @{ about = 'Task Manager is off'; values = @(New-NetwatchValue user $NetwatchSystem 'DisableTaskMgr' 1) }
        'no-registry-editor'   = @{ about = 'Registry Editor is off'; values = @(New-NetwatchValue user $NetwatchSystem 'DisableRegistryTools' 1) }
        'no-command-prompt'    = @{ about = 'the command prompt is off (scripts still run)'; values = @(New-NetwatchValue user 'Software\Policies\Microsoft\Windows\System' 'DisableCMD' 2) }
        'no-powershell'        = @{ about = 'PowerShell is stopped'; values = @(); apps = @('powershell.exe', 'powershell_ise.exe', 'pwsh.exe') }
        'no-control-panel'     = @{ about = 'Control Panel and Settings are off'; values = @(New-NetwatchValue user $NetwatchExplorer 'NoControlPanel' 1) }
        'no-run-dialog'        = @{ about = 'the Run dialog is off'; values = @(New-NetwatchValue user $NetwatchExplorer 'NoRun' 1) }
        'no-removable-storage' = @{ about = 'USB drives and other removable storage are refused'; values = @(New-NetwatchValue user 'Software\Policies\Microsoft\Windows\RemovableStorageDevices' 'Deny_All' 1) }
        'safe-search'          = @{ about = 'Google and Bing SafeSearch are forced in Edge and Chrome'; values = @(
                (New-NetwatchValue machine $NetwatchEdge 'ForceBingSafeSearch' 2), (New-NetwatchValue machine $NetwatchEdge 'ForceGoogleSafeSearch' 1),
                (New-NetwatchValue machine $NetwatchChrome 'ForceGoogleSafeSearch' 1)) }
        'youtube-strict'       = @{ about = 'YouTube Restricted Mode is strict'; values = @(& $both 'ForceYouTubeRestrict' 2) }
        'youtube-moderate'     = @{ about = 'YouTube Restricted Mode is moderate'; values = @(& $both 'ForceYouTubeRestrict' 1) }
        'no-private-browsing'  = @{ about = 'InPrivate and Incognito windows are off'; values = @(
                (New-NetwatchValue machine $NetwatchEdge 'InPrivateModeAvailability' 1), (New-NetwatchValue machine $NetwatchChrome 'IncognitoModeAvailability' 1)) }
        'no-browser-guest'     = @{ about = 'no guest or extra browser profiles'; values = @((& $both 'BrowserGuestModeEnabled' 0) + (& $both 'BrowserAddPersonEnabled' 0)) }
        'browser-doh-off'      = @{ about = 'browsers use the computer''s DNS, so site blocking holds'; values = @(& $both 'DnsOverHttpsMode' 'off' 'String') }
        'tailscale-unattended' = @{ about = 'Tailscale stays connected when nobody is signed in'; values = @(New-NetwatchValue machine 'SOFTWARE\Policies\Tailscale' 'UnattendedMode' 'always' 'String') }
    }
}

function Get-NetwatchPolicyNames { @((Get-NetwatchPolicyCatalog).Keys) }

# DNS servers by name. "default" leaves the adapters as Windows set them.
$NetwatchDns = [ordered]@{
    default = @()
    family  = @('1.1.1.3', '1.0.0.3')        # Cloudflare for Families: malware and adult content blocked
}
function Get-NetwatchDnsNames { @($NetwatchDns.Keys) }

function New-NetwatchPlan($Level, $Config) {
    # The plan for $Level, with the config's baseline added. Two policies that set the same value
    # (youtube-strict and youtube-moderate) give the stricter, which is the higher number.
    $catalog = Get-NetwatchPolicyCatalog
    $names = @(@($Config.baseline) + @($Level.policies) | Where-Object { $_ } | Select-Object -Unique)
    $values = [ordered]@{}
    $apps = [System.Collections.Generic.List[string]]::new()
    foreach ($n in $names) {
        $p = $catalog[$n]
        if (-not $p) { continue }                                     # reported by validate; not a reason to stop
        foreach ($v in $p.values) {
            $key = "$($v.scope)|$($v.path)|$($v.name)".ToLowerInvariant()
            $had = $values[$key]
            if (-not $had -or ($v.value -is [int] -and $had.value -is [int] -and $v.value -gt $had.value)) { $values[$key] = $v }
        }
        foreach ($a in @($p.apps)) { if ($a) { $apps.Add($a) } }
    }
    foreach ($a in @($Level.blockApps)) { if ($a) { $apps.Add($a) } }
    # Ordinal order, so the DisallowRun numbering is the same on every computer.
    [string[]]$apps = @($apps | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
    [Array]::Sort($apps, [StringComparer]::Ordinal)
    # Explorer's own list of programs it will not start. Stopping them on the tick (lib/Enforce.ps1)
    # also catches a program started some other way, or copied under another folder.
    if ($apps) {
        $values["user|$NetwatchExplorer|disallowrun".ToLowerInvariant()] = New-NetwatchValue user $NetwatchExplorer 'DisallowRun' 1
        for ($i = 0; $i -lt $apps.Count; $i++) {
            $values["user|$NetwatchExplorer\DisallowRun|$($i + 1)".ToLowerInvariant()] = New-NetwatchValue user "$NetwatchExplorer\DisallowRun" ([string]($i + 1)) $apps[$i] 'String'
        }
    }
    $sites = @(@($Level.blockSites) | Where-Object { $_ } | ForEach-Object { $s = $_.ToLowerInvariant(); $s; if ($s -notlike 'www.*') { "www.$s" } } | Sort-Object -Unique)
    [pscustomobject]@{
        level    = $Level.name
        registry = @($values.Values)
        apps     = $apps
        sites    = $sites
        dns      = @($NetwatchDns[($Level.dns ? $Level.dns : 'default')])
    }
}
