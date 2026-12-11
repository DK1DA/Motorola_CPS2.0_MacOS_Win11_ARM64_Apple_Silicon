# Run in an elevated PowerShell:
#   powershell -ExecutionPolicy Bypass -File C:\R7Driver\install.ps1
# Creates a local code-signing certificate, signs a catalog for mototrbo_arm64.inf,
# and installs the INF. The INF only references Microsoft's in-box RNDIS driver.
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$inf = Join-Path $dir 'mototrbo_arm64.inf'
$cat = Join-Path $dir 'mototrbo_arm64.cat'
$subject = 'CN=R7 Local Driver Signing'

$cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -eq $subject | Select-Object -First 1
if (-not $cert) {
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $subject `
        -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddYears(10)
}
$cer = Join-Path $env:TEMP 'r7-local-signing.cer'
Export-Certificate -Cert $cert -FilePath $cer | Out-Null
Import-Certificate -FilePath $cer -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
Import-Certificate -FilePath $cer -CertStoreLocation Cert:\LocalMachine\TrustedPublisher | Out-Null

if (Test-Path $cat) { Remove-Item $cat }
New-FileCatalog -Path $inf -CatalogFilePath $cat -CatalogVersion 2.0 | Out-Null
$sig = Set-AuthenticodeSignature -FilePath $cat -Certificate $cert -HashAlgorithm SHA256
Write-Host "Catalog signature: $($sig.Status)"

pnputil /add-driver $inf /install
Write-Host ''
Get-PnpDevice | Where-Object InstanceId -like '*VID_0CAD*' |
    Format-List FriendlyName, Status, Class, InstanceId, Problem
