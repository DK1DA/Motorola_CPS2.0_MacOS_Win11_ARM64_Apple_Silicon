# Removes the local INF and the local signing certificate again (elevated PowerShell).
$pkgs = pnputil /enum-drivers | Out-String
$blocks = $pkgs -split "(\r?\n){2,}" | Where-Object { $_ -match 'mototrbo_arm64.inf' }
foreach ($b in $blocks) {
    if ($b -match '(oem\d+\.inf)') { pnputil /delete-driver $Matches[1] /uninstall /force }
}
foreach ($store in 'My','Root','TrustedPublisher') {
    Get-ChildItem "Cert:\LocalMachine\$store" | Where-Object Subject -eq 'CN=R7 Local Driver Signing' | Remove-Item
}
Write-Host 'Done. Unplug/replug the radio.'
