param(
    [ValidateRange(1024,65535)][int]$Port = 4377,
    # The app passes its own executable (installed or development copy).
    [string]$Program = (Join-Path $PSScriptRoot 'node_modules\electron\dist\electron.exe')
)
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script in PowerShell as administrator to add the Windows Firewall rule.'
}
$programPath = $Program
if (-not (Test-Path -LiteralPath $programPath)) { throw "The BISU DMS program was not found at $programPath." }
$ruleName = "BISU-DMS-Office-Portal-$Port"
if (-not (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name $ruleName -DisplayName "BISU DMS Office Portal (TCP $Port)" -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -Program $programPath -RemoteAddress LocalSubnet -Profile Any | Out-Null
}
else {
    Set-NetFirewallRule -Name $ruleName -Enabled True -Action Allow -Direction Inbound -Profile Any | Out-Null
    Get-NetFirewallRule -Name $ruleName | Get-NetFirewallApplicationFilter | Set-NetFirewallApplicationFilter -Program $programPath | Out-Null
    Get-NetFirewallRule -Name $ruleName | Get-NetFirewallAddressFilter | Set-NetFirewallAddressFilter -RemoteAddress LocalSubnet | Out-Null
    Get-NetFirewallRule -Name $ruleName | Get-NetFirewallPortFilter | Set-NetFirewallPortFilter -Protocol TCP -LocalPort $Port | Out-Null
}
Write-Host "Office portal allowed on TCP $Port from the local subnet only, for this desktop executable."
