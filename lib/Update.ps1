# Keeps the installed Netwatch on the newest commit of its repository's branch, as HERA's
# lib/SelfUpdate.ps1 keeps HERA: check, load the new version once in a separate process, and only
# then put it in place. A version that does not load is rejected and never tried again; the next
# commit is.
#
# The install folder is not a git clone, so the code comes from GitHub's API as a zip, and no git
# is needed on the child's computer. A public repository needs no token; a private fork needs a
# fine-grained one that can only read its contents (setup.ps1 asks for it then). The token lives
# in config.local.json, which only Administrators and SYSTEM can read. Unauthenticated, GitHub
# allows 60 calls an hour, and a check every 15 minutes uses 4.
#
# config.local.json:
#   "update": { "enabled": true, "repo": "gamma2653/Netwatch", "branch": "main", "token": "", "everyMinutes": 15 }
#
# The tick (netwatch.ps1 tick) checks when everyMinutes have passed since the last check;
# `netwatch.ps1 update` checks now. state/update.json: installed, checkedAt, rejected, lastError.
# What is replaced is $NetwatchShipped; config.local.json, levels.local/, state/ and logs/ are the
# computer's own and never touched. The version it replaced is kept in state/update/previous.

# What an install holds of the repository. setup.ps1 has the same list ($Shipped); a test keeps them in step.
$NetwatchShipped = @('netwatch.ps1', 'lib', 'scripts', 'levels', 'config.example.json', 'README.md', 'POLICY.md')
$NetwatchControlTask = 'Netwatch Control Page'

function Get-NetwatchUpdateFile { Join-Path $script:StateDir 'update.json' }
function Get-NetwatchUpdateState { Read-NetwatchJson (Get-NetwatchUpdateFile) @{} }
function Set-NetwatchUpdateState([hashtable]$Values) {
    $s = Get-NetwatchUpdateState
    foreach ($k in $Values.Keys) { $s[$k] = $Values[$k] }
    Save-NetwatchJson (Get-NetwatchUpdateFile) $s
}

# --- The calls that reach outside, which the tests replace ----------------------------------

function Invoke-NetwatchGitHub([string]$Path, [string]$Token, [string]$Accept = 'application/vnd.github+json', [string]$OutFile) {
    # One GitHub API call. A generic client name: nothing about this computer or its owner.
    $headers = @{ Accept = $Accept; 'User-Agent' = 'netwatch-updater'; 'X-GitHub-Api-Version' = '2022-11-28' }
    if ($Token) { $headers.Authorization = "Bearer $Token" }
    $call = @{ Uri = "https://api.github.com/$Path"; Headers = $headers; TimeoutSec = 120; UseBasicParsing = $true }
    if ($OutFile) { Invoke-WebRequest @call -OutFile $OutFile | Out-Null; return }
    # The commit id comes as application/vnd.github.sha, which PowerShell does not take for text.
    $content = (Invoke-WebRequest @call).Content
    ($content -is [byte[]]) ? [System.Text.Encoding]::UTF8.GetString($content) : $content
}
function Test-NetwatchStagedVersion([string]$Dir) {
    # Whether the version in $Dir loads and finds the config and levels sound, in a process of its own.
    $pwsh = (Get-Process -Id $PID).Path
    & $pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $Dir 'netwatch.ps1') validate *> $null
    $LASTEXITCODE -eq 0
}
function Restart-NetwatchControlPage {
    # The control page holds the old code in memory. Nothing to do when it is not a task here.
    if (-not (Get-ScheduledTask -TaskName $NetwatchControlTask -ErrorAction SilentlyContinue)) { return }
    Stop-ScheduledTask -TaskName $NetwatchControlTask -ErrorAction SilentlyContinue
    Start-ScheduledTask -TaskName $NetwatchControlTask -ErrorAction SilentlyContinue
}

# --- Checking and updating ------------------------------------------------------------------

function Get-NetwatchUpdateSettings($Config) {
    $u = $Config.update
    @{
        enabled      = ($u.enabled -isnot [bool]) -or $u.enabled
        repo         = "$($u.repo)".Trim()
        branch       = ("$($u.branch)".Trim() ? "$($u.branch)".Trim() : 'main')
        token        = "$($u.token)".Trim()
        everyMinutes = [Math]::Max(1, [int]($u.everyMinutes ?? 15))
    }
}

function Test-NetwatchUpdateDue($Settings, $State, [datetime]$Now = (Get-Date)) {
    if (-not $State.checkedAt) { return $true }
    try { ($Now - [datetime]$State.checkedAt).TotalMinutes -ge $Settings.everyMinutes } catch { $true }
}

function Copy-NetwatchShipped([string]$From, [string]$To) {
    # The shipped files and folders from $From over those in $To. A folder is replaced whole, so a
    # file the new version no longer has does not stay behind.
    foreach ($item in $NetwatchShipped) {
        $src = Join-Path $From $item
        $dst = Join-Path $To $item
        if (-not (Test-Path -LiteralPath $src)) { continue }
        if (Test-Path -LiteralPath $src -PathType Container) {
            Remove-Item -LiteralPath $dst -Recurse -Force -ErrorAction SilentlyContinue
            Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
        } else { Copy-Item -LiteralPath $src -Destination $dst -Force }
    }
}

function Invoke-NetwatchUpdate($Config, [switch]$Force, [switch]$DryRun, [datetime]$Now = (Get-Date)) {
    # Updates when there is a new version. Returns a line saying what happened, or $null when it
    # was not time to check.
    $s = Get-NetwatchUpdateSettings $Config
    if (-not $s.enabled) { return 'Updates are off (update.enabled in config.local.json).' }
    if (-not $s.repo) { return 'No repository to update from (update.repo in config.local.json).' }
    $state = Get-NetwatchUpdateState
    if (-not $Force -and -not (Test-NetwatchUpdateDue $s $state $Now)) { return $null }

    try { $sha = "$(Invoke-NetwatchGitHub "repos/$($s.repo)/commits/$($s.branch)" $s.token 'application/vnd.github.sha')".Trim() }
    catch {
        $why = "could not ask GitHub for $($s.repo)@$($s.branch): $($_.Exception.Message)$($s.token ? '' : ' (no update.token: a private repository needs one)')"
        if (-not $DryRun) { Set-NetwatchUpdateState @{ checkedAt = $Now.ToString('o'); lastError = $why } }
        return "Update check failed: $why"
    }
    if ($sha -notmatch '^[0-9a-f]{40}$') { return "Update check failed: GitHub answered '$sha', not a commit." }
    if (-not $DryRun) { Set-NetwatchUpdateState @{ checkedAt = $Now.ToString('o'); lastError = $null } }
    $short = $sha.Substring(0, 7)
    if ($sha -eq $state.installed) { return "Up to date ($short)." }
    if ($sha -in @($state.rejected)) { return "$short did not load before, so it is not tried again; waiting for the next commit." }
    if ($DryRun) { return "Would update to $short." }

    $work = Join-Path $script:StateDir 'update'
    $zip = Join-Path $work "$sha.zip"
    $unpacked = Join-Path $work $sha
    try {
        New-Item -ItemType Directory -Force $work | Out-Null
        Remove-Item -LiteralPath $unpacked -Recurse -Force -ErrorAction SilentlyContinue
        Invoke-NetwatchGitHub "repos/$($s.repo)/zipball/$sha" $s.token 'application/vnd.github+json' $zip
        Expand-Archive -LiteralPath $zip -DestinationPath $unpacked -Force
        # The zip holds one folder, <owner>-<repo>-<sha>.
        $staged = @(Get-ChildItem -LiteralPath $unpacked -Directory)
        $staged = ($staged.Count -eq 1) ? $staged[0].FullName : $unpacked
        foreach ($need in 'netwatch.ps1', 'lib', 'levels') {
            if (-not (Test-Path -LiteralPath (Join-Path $staged $need))) { throw "the download has no $need" }
        }
        # Loaded with this computer's own config and levels, as it will run.
        foreach ($own in 'config.local.json', 'levels.local') {
            $p = Join-Path $script:Root $own
            if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination $staged -Recurse -Force }
        }
        if (-not (Test-NetwatchStagedVersion $staged)) {
            Set-NetwatchUpdateState @{ rejected = @(@($state.rejected) + $sha | Where-Object { $_ } | Select-Object -Last 20); lastError = "$short did not load (netwatch.ps1 validate failed)" }
            Write-Log "update: $short did not load, so it was not put in place and will not be tried again" 'error'
            return "Update to $short rejected: it did not load."
        }

        $previous = Join-Path $work 'previous'
        Remove-Item -LiteralPath $previous -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $previous | Out-Null
        Copy-NetwatchShipped $script:Root $previous
        try { Copy-NetwatchShipped $staged $script:Root }
        catch {
            # Half a version is worse than the old one.
            Copy-NetwatchShipped $previous $script:Root
            throw "putting it in place failed, so the previous version was put back: $($_.Exception.Message)"
        }
        Set-NetwatchUpdateState @{ installed = $sha; installedAt = $Now.ToString('o'); lastError = $null }
        Add-NetwatchAudit 'netwatch' 'update' "to $short (from $(if ($state.installed) { "$($state.installed)".Substring(0, 7) } else { 'an unknown version' }))" $Now
        Restart-NetwatchControlPage
        "Updated to $short."
    } catch {
        Set-NetwatchUpdateState @{ lastError = "update to $short failed: $($_.Exception.Message)" }
        Write-Log "update to $short failed: $($_.Exception.Message)" 'error'
        "Update to $short failed: $($_.Exception.Message)"
    } finally {
        Remove-Item -LiteralPath $zip, $unpacked -Recurse -Force -ErrorAction SilentlyContinue
    }
}
