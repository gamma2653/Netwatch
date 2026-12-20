<#
  Runs Netwatch's tests (Pester 5). No test changes this computer: the calls that would are mocked.

    ./scripts/test.ps1               # every test
    ./scripts/test.ps1 Tick WebApp   # only the test files whose name contains one of these

  Exits with the number of failed tests.
#>
param([Parameter(Position = 0, ValueFromRemainingArguments)][string[]]$Name)
$ErrorActionPreference = 'Stop'
$files = @(Get-ChildItem (Join-Path (Split-Path $PSScriptRoot -Parent) 'tests') -Filter *.Tests.ps1 | Sort-Object Name)
if ($Name) {
    $files = @($files | Where-Object { $f = $_.BaseName; @($Name | Where-Object { $f -like "*$_*" }) })
    if (-not $files) { Write-Host "No test file matches: $($Name -join ', ')"; exit 1 }
}
Import-Module Pester -MinimumVersion 5.0
$config = New-PesterConfiguration
$config.Run.Path = @($files.FullName)
$config.Run.PassThru = $true
$config.Output.Verbosity = 'None'
$r = Invoke-Pester -Configuration $config
foreach ($t in $r.Failed) { Write-Host "FAIL  $($t.ExpandedPath)`n      $((($t.ErrorRecord | ForEach-Object { $_.Exception.Message }) -join ' | ') -replace '\s+', ' ')" }
foreach ($c in $r.FailedContainers) { Write-Host "FAIL  $($c.Item): $($c.ErrorRecord)" }
Write-Host ("{0} file(s), {1} test(s): {2} passed, {3} failed, {4} skipped, in {5:n0} s" -f $files.Count, $r.TotalCount, $r.PassedCount, $r.FailedCount, ($r.SkippedCount + $r.NotRunCount), $r.Duration.TotalSeconds)
exit ($r.FailedCount + @($r.FailedContainers).Count)
