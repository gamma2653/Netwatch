# Dot-sourced by every test file in its BeforeAll: a folder of its own with the shipped levels,
# and lib/ loaded. Nothing a test does reaches the real state/, hosts file or registry: the
# functions that change the system are mocked in each test that gets near them.
$script:RepoRoot  = Split-Path $PSScriptRoot -Parent
$script:Root      = Join-Path ([IO.Path]::GetTempPath()) "netwatch-test-$PID-$([guid]::NewGuid().ToString('n').Substring(0, 6))"
$script:StateDir  = Join-Path $Root 'state'
$script:LogsDir   = Join-Path $Root 'logs'
$script:LevelsDir = Join-Path $Root 'levels'
New-Item -ItemType Directory -Force $StateDir, $LogsDir | Out-Null
Copy-Item -Recurse (Join-Path $RepoRoot 'levels') $LevelsDir
foreach ($f in Get-ChildItem (Join-Path $RepoRoot 'lib') -Filter *.ps1) { . $f.FullName }
$script:HostsFile = Join-Path $Root 'hosts'
$script:Quiet = $true

function Remove-TestRoot { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }
function Reset-TestState { Get-ChildItem -LiteralPath $script:StateDir -File | Remove-Item -Force }
function New-TestConfig([hashtable]$Over = @{}) {
    Merge-NetwatchTable $NetwatchDefaults (Merge-NetwatchTable @{ child = @{ account = 'kid' }; parents = @{ devices = @('parent-phone'); logins = @('mum@example.com') } } $Over)
}
