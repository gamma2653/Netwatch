# Where the programs Netwatch calls are, and what this computer's own addresses are.
# Netwatch runs on Windows only: it manages a Windows account. The tests run anywhere pwsh does,
# with the parts that touch the system replaced.

function Find-NetwatchProgram([string]$Name, [string[]]$Usual = @()) {
    # The program from PATH, else the first of $Usual that is there, else $null.
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($p in $Usual) { if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p } }
    $null
}

function Find-NetwatchTailscale {
    Find-NetwatchProgram 'tailscale' @('C:\Program Files\Tailscale\tailscale.exe')
}

function Test-LocalAddress([System.Net.IPAddress]$Address) {
    # Whether $Address is one of this computer's own (loopback included).
    if (-not $Address) { return $false }
    if ($Address.IsIPv4MappedToIPv6) { $Address = $Address.MapToIPv4() }
    if ([System.Net.IPAddress]::IsLoopback($Address)) { return $true }
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            foreach ($u in $nic.GetIPProperties().UnicastAddresses) { if ($u.Address.Equals($Address)) { return $true } }
        }
    } catch { }
    $false
}

function Test-NetwatchAdmin {
    # Whether this process may change the machine: an elevated administrator, or SYSTEM.
    if (-not $IsWindows) { return $false }
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    ([System.Security.Principal.WindowsPrincipal]::new($id)).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator) -or $id.IsSystem
}
