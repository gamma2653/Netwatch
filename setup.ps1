<#
.SYNOPSIS
  Sets Netwatch up on the child's computer from nothing: installs what it needs, joins the tailnet,
  writes the config and turns it on, auto-update included. Run it again only to change what it
  asks about; the config and state are kept.

.DESCRIPTION
  It asks only for what it cannot find out and was not given:
    - the child's account, when this computer has more than one standard user to choose from;
    - the parent devices, picked from the tailnet's devices, when neither -ParentDevices nor
      -ParentLogins is given;
    - a Tailscale sign-in, when the computer is not on a tailnet and no -AuthKey is given;
    - whether to make the child's account a standard user, when it is an administrator;
    - a GitHub token for updates, when the repository cannot be read without one and no
      -UpdateToken (or -NoAutoUpdate) is given.
  With everything given (or with -NonInteractive), it asks nothing, and stops with the parameter
  to pass when something is missing. The Windows elevation prompt is the one it cannot skip.

  Written for Windows PowerShell 5.1 as well as 7, because a new computer has only 5.1.
  setup.cmd starts it by double-click.

.EXAMPLE
  .\setup.cmd                                                        # asks for what it needs
  .\setup.ps1 -ChildAccount kid -ParentDevices parent-phone -AuthKey tskey-auth-...   # asks nothing
  .\setup.ps1 -DryRun                                                # say what it would do
#>
[CmdletBinding()]
param(
    [string]$ChildAccount,
    [string[]]$ParentDevices,
    [string[]]$ParentLogins,
    [string]$AuthKey,
    [string]$UpdateToken,
    [switch]$NoAutoUpdate,
    [string]$DefaultLevel,
    [int]$Port = 2590,
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'Netwatch'),
    [switch]$DemoteChild,
    [switch]$NonInteractive,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$Source = $PSScriptRoot
$PwshExe = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
$TailscaleExe = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
# What is copied to the install folder. Not the tests or the repository. Keep in step with
# $NetwatchShipped in lib/Update.ps1 (tests/Setup.Tests.ps1 checks).
$Shipped = 'netwatch.ps1', 'lib', 'scripts', 'levels', 'config.example.json', 'README.md', 'POLICY.md'

# --- Helpers, kept free of side effects where they can be (tests/Setup.Tests.ps1) ----------

function Split-SetupList([string[]]$Values) {
    # A list given as "a,b" (as -File passes it) or as separate values, trimmed.
    @($Values | ForEach-Object { "$_" -split '[,;]' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Test-SetupCanPrompt {
    if ($NonInteractive -or -not [Environment]::UserInteractive) { return $false }
    -not ([Environment]::GetCommandLineArgs() | Where-Object { $_ -like '-NonI*' })
}

function Stop-Setup([string]$Why) { throw "Setup stopped: $Why" }

function Read-SetupChoice([string]$Question, [string]$Missing) {
    # The answer to $Question, or stops with $Missing (what to pass) when no one can be asked.
    if (-not (Test-SetupCanPrompt)) { Stop-Setup "$Missing (this run cannot ask)." }
    Read-Host $Question
}

function Select-SetupChildCandidates($Users, [string[]]$Admins) {
    # The accounts that could be the child's: enabled local users that are not administrators and
    # not Windows' own (Administrator, Guest, DefaultAccount, WDAGUtilityAccount: their RIDs are below 1000).
    @($Users | Where-Object {
        $_.Enabled -and $Admins -notcontains $_.Name -and ([int](("$($_.SID)" -split '-')[-1]) -ge 1000)
    } | ForEach-Object { $_.Name })
}

function ConvertFrom-SetupTailscaleStatus($Status) {
    # From `tailscale status --json`: @{ running; self; suffix; peers = @(@{ name; login; os }) }.
    $users = @{}
    if ($Status.User) { foreach ($p in $Status.User.PSObject.Properties) { $users[$p.Name] = $p.Value.LoginName } }
    $suffix = "$($Status.MagicDNSSuffix)".Trim('.')
    $peers = @()
    if ($Status.Peer) {
        foreach ($p in $Status.Peer.PSObject.Properties) {
            $dns = "$($p.Value.DNSName)".TrimEnd('.')
            $name = if ($suffix -and $dns.EndsWith(".$suffix")) { $dns.Substring(0, $dns.Length - $suffix.Length - 1) } else { "$($p.Value.HostName)".ToLowerInvariant() }
            $login = "$($users["$($p.Value.UserID)"])"
            if ($p.Value.Tags) { $login = 'tagged-devices' }
            $peers += @{ name = $name; login = $login; os = "$($p.Value.OS)" }
        }
    }
    @{
        running = ($Status.BackendState -eq 'Running')
        self    = if ($Status.Self) { @($Status.Self.TailscaleIPs | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' })[0] } else { $null }
        suffix  = $suffix
        peers   = @($peers | Sort-Object { $_.name })
    }
}

function Resolve-SetupPicks([string]$Answer, $Peers) {
    # "1, 3" or "parent-phone" as device names from $Peers. Unknown picks stop setup.
    $out = @()
    foreach ($pick in Split-SetupList @($Answer)) {
        if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le @($Peers).Count) { $out += @($Peers)[[int]$pick - 1].name }
        elseif (@($Peers | Where-Object { $_.name -eq $pick.ToLowerInvariant() })) { $out += $pick.ToLowerInvariant() }
        else { Stop-Setup "'$pick' is not one of the devices listed." }
    }
    @($out | Select-Object -Unique)
}

function Test-SetupRepoAccess([string]$Repo, [string]$Branch, [string]$Token) {
    # The commit $Branch of $Repo is on, when $Token (or no token) can read it; otherwise $null.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ Accept = 'application/vnd.github.sha'; 'User-Agent' = 'netwatch-setup' }
    if ($Token) { $headers.Authorization = "Bearer $Token" }
    try { $content = (Invoke-WebRequest -Uri "https://api.github.com/repos/$Repo/commits/$Branch" -Headers $headers -UseBasicParsing -TimeoutSec 30).Content }
    catch { return $null }
    # The commit id comes as application/vnd.github.sha, which PowerShell does not take for text.
    if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
    $sha = "$content".Trim()
    if ($sha -match '^[0-9a-f]{40}$') { $sha } else { $null }
}

function Invoke-SetupStep([string]$What, [scriptblock]$Do) {
    if ($DryRun) { Write-Host "would: $What"; return }
    Write-Host "-> $What"
    & $Do
}

# Dot-sourced by the tests: the helpers only.
if ($MyInvocation.InvocationName -eq '.') { return }

# A stop is a message for the person running setup, not a stack trace.
trap { Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red; exit 1 }

# --- Run as administrator --------------------------------------------------------------------

$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($DryRun) { Write-Host 'Not elevated: the dry run goes on, but cannot read everything.' }
    else {
        # Start again elevated, with the same parameters. Lists go as "a,b" (Split-SetupList reads them).
        $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
        foreach ($k in $PSBoundParameters.Keys) {
            $v = $PSBoundParameters[$k]
            if ($v -is [switch]) { if ($v) { $argv += "-$k" } }
            else { $argv += "-$k"; $argv += "`"$((@($v)) -join ',')`"" }
        }
        Write-Host 'Netwatch changes the whole computer, so Windows will ask to let setup run as administrator.'
        $p = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argv -Verb RunAs -Wait -PassThru
        exit $p.ExitCode
    }
}

$ParentDevices = Split-SetupList $ParentDevices
$ParentLogins = Split-SetupList $ParentLogins

# --- 1. What Netwatch needs ------------------------------------------------------------------

function Install-SetupPackage([string]$Id, [string]$Exe, [string]$Label) {
    if (Test-Path -LiteralPath $Exe) { Write-Host "ok: $Label is installed"; return }
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) { Stop-Setup "$Label is missing and winget is not here to install it. Install App Installer from the Microsoft Store, or $Label by hand, and run setup again." }
    Invoke-SetupStep "install $Label (winget $Id)" {
        & $winget.Source install --id $Id --exact --silent --scope machine --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
        if (-not (Test-Path -LiteralPath $Exe)) { Stop-Setup "winget did not install $Label (exit $LASTEXITCODE)." }
    }
}
Install-SetupPackage 'Microsoft.PowerShell' $PwshExe 'PowerShell 7'
Install-SetupPackage 'Tailscale.Tailscale' $TailscaleExe 'Tailscale'

# --- 2. On the tailnet -----------------------------------------------------------------------

function Get-SetupTailscale {
    if (-not (Test-Path -LiteralPath $TailscaleExe)) { return @{ running = $false; peers = @() } }
    try { ConvertFrom-SetupTailscaleStatus ((& $TailscaleExe status --json 2>$null | Out-String) | ConvertFrom-Json) }
    catch { @{ running = $false; peers = @() } }
}
$ts = Get-SetupTailscale
if ($ts.running) { Write-Host "ok: on the tailnet as $($ts.self)" }
else {
    if (-not $AuthKey -and -not $DryRun) {
        Write-Host 'This computer is not on a tailnet. Best: an auth key made with a tag (tag:netwatch) in the Tailscale admin console, so the computer belongs to no one''s login.'
        $AuthKey = Read-SetupChoice 'Paste an auth key, or press Enter to sign in through the browser' 'pass -AuthKey, or sign this computer in to Tailscale first'
    }
    Invoke-SetupStep 'join the tailnet (Tailscale stays connected when nobody is signed in)' {
        $up = @('up', '--unattended', '--reset')
        if ($AuthKey) { $up += "--auth-key=$AuthKey" } else { Write-Host 'Sign in at the address Tailscale shows next.' }
        & $TailscaleExe @up | Out-Host
        if ($LASTEXITCODE -ne 0) { Stop-Setup "tailscale up failed (exit $LASTEXITCODE)." }
    }
    $ts = Get-SetupTailscale
}
if ($ts.running) { Invoke-SetupStep 'keep Tailscale connected when nobody is signed in' { & $TailscaleExe set --unattended=true 2>$null | Out-Null } }

# --- 3. The config ---------------------------------------------------------------------------

$configFile = Join-Path $InstallDir 'config.local.json'
$config = $null
if (Test-Path -LiteralPath $configFile) {
    $config = Get-Content -LiteralPath $configFile -Raw | ConvertFrom-Json
    Write-Host "ok: keeping the config in $configFile (parameters given now replace its values)"
}

# The child's account.
$admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction SilentlyContinue | ForEach-Object { ("$($_.Name)" -split '\\')[-1] })
if (-not $ChildAccount -and $config -and $config.child.account) { $ChildAccount = $config.child.account }
if (-not $ChildAccount) {
    $candidates = Select-SetupChildCandidates (Get-LocalUser) $admins
    if ($candidates.Count -eq 1) { $ChildAccount = $candidates[0]; Write-Host "ok: the child's account is $ChildAccount, the only standard user here" }
    else {
        $list = ($candidates | ForEach-Object { "  $_" }) -join "`n"
        if (-not $candidates) { Stop-Setup 'there is no standard user on this computer for the child. Make one (Settings > Accounts > Other users) and run setup again, or pass -ChildAccount.' }
        Write-Host "The standard users here:`n$list"
        $ChildAccount = Read-SetupChoice 'Which is the child''s account' 'pass -ChildAccount'
        if ($candidates -notcontains $ChildAccount) { Stop-Setup "'$ChildAccount' is not one of them." }
    }
}
if (-not (Get-LocalUser -Name $ChildAccount -ErrorAction SilentlyContinue)) { Stop-Setup "there is no local account '$ChildAccount'." }
if ($admins -contains $ChildAccount) {
    if (-not $DemoteChild) {
        $a = Read-SetupChoice "$ChildAccount is an administrator, which could undo everything. Make it a standard user? [y/N]" "$ChildAccount is an administrator: pass -DemoteChild to make it a standard user"
        if ($a -notmatch '^(y|yes)$') { Stop-Setup "$ChildAccount must be a standard user." }
    }
    Invoke-SetupStep "make $ChildAccount a standard user" {
        Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $ChildAccount -ErrorAction SilentlyContinue
        Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member $ChildAccount
    }
}

# The parents.
if (-not $ParentDevices -and -not $ParentLogins -and $config) {
    $ParentDevices = @($config.parents.devices | Where-Object { $_ }); $ParentLogins = @($config.parents.logins | Where-Object { $_ })
}
if (-not $ParentDevices -and -not $ParentLogins) {
    $peers = @($ts.peers | Where-Object { $_.login -ne 'tagged-devices' })
    if (-not $peers) { Stop-Setup 'no parent device was given and the tailnet shows none to pick from: pass -ParentDevices or -ParentLogins.' }
    Write-Host 'Which devices may change Netwatch''s settings? The tailnet''s devices:'
    for ($i = 0; $i -lt $peers.Count; $i++) { Write-Host ('  {0,2}. {1,-28} {2,-10} {3}' -f ($i + 1), $peers[$i].name, $peers[$i].os, $peers[$i].login) }
    $ParentDevices = Resolve-SetupPicks (Read-SetupChoice 'Numbers or names, separated by commas' 'pass -ParentDevices or -ParentLogins') $peers
}

# Updates.
$update = [ordered]@{ enabled = $true; repo = 'gamma2653/Netwatch'; branch = 'main'; token = ''; everyMinutes = 15 }
if ($config -and $config.update) { foreach ($p in $config.update.PSObject.Properties) { $update[$p.Name] = $p.Value } }
if ($UpdateToken) { $update.token = $UpdateToken }
if ($NoAutoUpdate) { $update.enabled = $false; Write-Host 'Auto-update is off (-NoAutoUpdate).' }
elseif ($update.enabled) {
    $head = Test-SetupRepoAccess $update.repo $update.branch $update.token
    if (-not $head -and $update.token) { Stop-Setup "the update token cannot read $($update.repo). It needs read access to the repository's Contents." }
    if (-not $head) {
        Write-Host "Netwatch updates itself from $($update.repo), which cannot be read without a token (a private fork?). Make a fine-grained token at"
        Write-Host '  https://github.com/settings/personal-access-tokens/new'
        Write-Host 'with access to that repository only, and Contents: Read-only. Nothing else.'
        $t = Read-SetupChoice 'Paste the token, or type skip to set up without auto-update' "$($update.repo) cannot be read without a token: pass -UpdateToken, or -NoAutoUpdate"
        if ($t -eq 'skip') { $update.enabled = $false }
        else {
            $head = Test-SetupRepoAccess $update.repo $update.branch $t.Trim()
            if (-not $head) { Stop-Setup "that token cannot read $($update.repo)." }
            $update.token = $t.Trim()
        }
    }
    if ($update.enabled) { Write-Host "ok: updates come from $($update.repo)@$($update.branch), now at $($head.Substring(0, 7))" }
}
# The version being installed, when this folder is a clean clone, so the first update check
# does not download what is already here.
$installedSha = $null
if ((Test-Path -LiteralPath (Join-Path $Source '.git')) -and (Get-Command git.exe -ErrorAction SilentlyContinue)) {
    $dirty = & git.exe -C $Source status --porcelain 2>$null
    if (-not $dirty) { $installedSha = "$(& git.exe -C $Source rev-parse HEAD 2>$null)".Trim() }
}

$address = $ts.self
if (-not $address -and -not $DryRun) { Stop-Setup 'Tailscale has no address for this computer yet.' }
$new = [ordered]@{
    child        = @{ account = $ChildAccount }
    defaultLevel = $(if ($DefaultLevel) { $DefaultLevel } elseif ($config -and $config.defaultLevel) { $config.defaultLevel } else { 'young' })
    server       = @{ address = $address; port = $(if ($PSBoundParameters.ContainsKey('Port') -or -not $config) { $Port } else { $config.server.port }) }
    parents      = @{ devices = @($ParentDevices); logins = @($ParentLogins) }
    update       = $update
}
if ($config) {
    # Keep the settings setup does not ask about (baseline, warnMinutes).
    foreach ($p in $config.PSObject.Properties) { if (-not $new.Contains($p.Name)) { $new[$p.Name] = $p.Value } }
}

# --- 4. The files ----------------------------------------------------------------------------

Invoke-SetupStep "copy Netwatch to $InstallDir (your own levels go in levels.local there, which is kept)" {
    New-Item -ItemType Directory -Force $InstallDir | Out-Null
    foreach ($item in $Shipped) {
        $from = Join-Path $Source $item
        $to = Join-Path $InstallDir $item
        # A folder is replaced whole, so nothing the new version dropped stays behind.
        if (Test-Path -LiteralPath $from -PathType Container) { Remove-Item -LiteralPath $to -Recurse -Force -ErrorAction SilentlyContinue }
        Copy-Item -LiteralPath $from -Destination $InstallDir -Recurse -Force
    }
    # Downloaded files carry a mark that blocks them from running as scripts.
    Get-ChildItem -LiteralPath $InstallDir -Recurse -File | Unblock-File
}
Invoke-SetupStep "write $configFile" {
    Set-Content -LiteralPath $configFile -Value ($new | ConvertTo-Json -Depth 5) -Encoding UTF8
    if ($installedSha) {
        $stateDir = Join-Path $InstallDir 'state'
        New-Item -ItemType Directory -Force $stateDir | Out-Null
        $u = @{}
        $uf = Join-Path $stateDir 'update.json'
        if (Test-Path -LiteralPath $uf) { try { (Get-Content -LiteralPath $uf -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $u[$_.Name] = $_.Value } } catch { } }
        $u.installed = $installedSha
        Set-Content -LiteralPath $uf -Value ($u | ConvertTo-Json -Depth 4) -Encoding UTF8
    }
}
if ($DryRun) {
    $shown = $new | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    if ($shown.update.token) { $shown.update.token = '(set)' }
    Write-Host "the config would be:`n$($shown | ConvertTo-Json -Depth 5)"
}

# --- 5. On -----------------------------------------------------------------------------------

Invoke-SetupStep 'register and start the tasks (scripts/install.ps1)' {
    & $PwshExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'scripts\install.ps1')
    if ($LASTEXITCODE -ne 0) { Stop-Setup "scripts/install.ps1 failed (exit $LASTEXITCODE)." }
    Start-Sleep -Seconds 5
    & $PwshExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'netwatch.ps1') status | Out-Host
}
if (-not $DryRun) {
    Write-Host ''
    Write-Host "Netwatch is on. Change it from $(@(@($ParentDevices) + @($ParentLogins)) -join ', ') at http://$($address):$($new.server.port)/"
    Write-Host "To take it away: & '$PwshExe' -File '$InstallDir\scripts\install.ps1' -Uninstall"
}
