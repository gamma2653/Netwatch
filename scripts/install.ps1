#requires -Version 7
<#
  Sets Netwatch up on the child's computer, from an elevated PowerShell. Run it again after
  changing config.local.json's server settings; it replaces what it made before.

    ./scripts/install.ps1 -DryRun      # say what it would do, and check the config
    ./scripts/install.ps1              # do it
    ./scripts/install.ps1 -Uninstall   # take it all away, the policies Netwatch set included

  What it does:
    1. checks the config and levels (netwatch.ps1 validate), and that the child's account is a
       standard user: an administrator could undo everything;
    2. lets only Administrators and SYSTEM into this folder, so the child can neither read the
       config nor change a level, a state file or the code;
    3. registers two tasks that run as SYSTEM: "Netwatch Tick" each minute, and "Netwatch Control
       Page" at startup (started again if it stops);
    4. lets the control page's port in through the firewall on the Tailscale interface only.
#>
param([switch]$DryRun, [switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$script:StateDir = Join-Path $Root 'state'; $script:LogsDir = Join-Path $Root 'logs'; $script:LevelsDir = Join-Path $Root 'levels'
foreach ($f in Get-ChildItem (Join-Path $Root 'lib') -Filter *.ps1) { . $f.FullName }
$Config = Get-NetwatchConfig
$pwsh = (Get-Process -Id $PID).Path
$entry = Join-Path $Root 'netwatch.ps1'
$tasks = 'Netwatch Tick', 'Netwatch Control Page'
$rule = 'Netwatch Control Page'

function Step([string]$What, [scriptblock]$Do) {
    if ($DryRun) { "would: $What" } else { "$What"; & $Do }
}

if (-not $IsWindows) { throw 'Netwatch runs on Windows.' }
if (-not (Test-NetwatchAdmin) -and -not $DryRun) { throw 'Run this from an elevated PowerShell.' }

if ($Uninstall) {
    foreach ($t in $tasks) { Step "remove the task '$t'" { Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue } }
    Step "remove the firewall rule '$rule'" { Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue }
    # A plan of nothing, without the baseline: every value Netwatch set is removed, the hosts
    # block goes and DNS goes back to automatic where Netwatch had set it.
    $empty = [pscustomobject]@{ level = 'uninstalled'; registry = @(); apps = @(); sites = @(); dns = @() }
    foreach ($c in Invoke-NetwatchPlan $empty $Config -DryRun:$DryRun) { $DryRun ? "would: $c" : $c }
    'The folder''s permissions are left as they are: reset them with icacls /reset /T if you want.'
    return
}

$problems = & $pwsh -NoProfile -File $entry validate
if ($LASTEXITCODE -ne 0) { $problems; throw 'Fix the problems above first (config.example.json shows every setting).' }

$admins = Get-LocalGroupMember -SID 'S-1-5-32-544' | ForEach-Object { ($_.Name -split '\\')[-1] }
if (($Config.child.account -split '\\')[-1] -in $admins) { throw "$($Config.child.account) is an administrator. Make it a standard user first: an administrator can undo anything Netwatch does." }

Step "let only Administrators and SYSTEM into $Root" {
    & icacls.exe $Root /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /T /Q | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls failed ($LASTEXITCODE)" }
}

$system = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$tick = @{
    TaskName  = 'Netwatch Tick'
    Action    = New-ScheduledTaskAction -Execute $pwsh -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$entry`" tick" -WorkingDirectory $Root
    Trigger   = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 1)
    Settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    Principal = $system
}
$serve = @{
    TaskName  = 'Netwatch Control Page'
    Action    = New-ScheduledTaskAction -Execute $pwsh -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$entry`" serve" -WorkingDirectory $Root
    Trigger   = New-ScheduledTaskTrigger -AtStartup
    # Tailscale's address may not be there yet at startup: the task is started again until it is.
    Settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    Principal = $system
}
foreach ($t in $tick, $serve) { Step "register the task '$($t.TaskName)', run as SYSTEM" { Register-ScheduledTask @t -Force | Out-Null } }

Step "let TCP $($Config.server.port) in on the Tailscale interface only" {
    Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName $rule -Direction Inbound -Protocol TCP -LocalPort $Config.server.port -LocalAddress $Config.server.address -InterfaceAlias 'Tailscale' -Action Allow | Out-Null
}
Step 'start both tasks now' { foreach ($t in $tasks) { Start-ScheduledTask -TaskName $t } }
"Done. The control page: http://$($Config.server.address):$($Config.server.port)/ from $(@(@($Config.parents.devices) + @($Config.parents.logins)) -join ', ')."
