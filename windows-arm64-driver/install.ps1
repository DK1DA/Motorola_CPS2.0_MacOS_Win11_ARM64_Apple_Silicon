# Run in an elevated PowerShell:
#   powershell -ExecutionPolicy Bypass -File C:\R7Driver\install.ps1
# Creates a local code-signing certificate, signs a catalog for mototrbo_arm64.inf,
# and installs the INF. The INF only references Microsoft's in-box RNDIS driver.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'This script must run in an elevated PowerShell (right-click > Run as administrator).'
}

# Adds the public certificate to a LocalMachine store. Uses the .NET store API first and
# falls back to certutil, because Import-Certificate can fail with E_ACCESSDENIED on some
# systems even when elevated.
function Add-CertToMachineStore([string]$CerPath, [string]$StoreName) {
    try {
        $pub = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($CerPath)
        $store = [System.Security.Cryptography.X509Certificates.X509Store]::new($StoreName, 'LocalMachine')
        $store.Open('ReadWrite')
        try { $store.Add($pub) } finally { $store.Close() }
    } catch {
        Write-Host "Store API failed for '$StoreName' ($($_.Exception.Message)); trying certutil."
        certutil -f -addstore $StoreName $CerPath | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not add the certificate to LocalMachine\$StoreName (certutil exit code $LASTEXITCODE)." }
    }
}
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
Add-CertToMachineStore $cer 'Root'
Add-CertToMachineStore $cer 'TrustedPublisher'

if (Test-Path $cat) { Remove-Item $cat }
New-FileCatalog -Path $inf -CatalogFilePath $cat -CatalogVersion 2.0 | Out-Null
$sig = Set-AuthenticodeSignature -FilePath $cat -Certificate $cert -HashAlgorithm SHA256
Write-Host "Catalog signature: $($sig.Status)"

pnputil /add-driver $inf /install
Write-Host ''
Get-PnpDevice | Where-Object InstanceId -like '*VID_0CAD*' |
    Format-List FriendlyName, Status, Class, InstanceId, Problem
