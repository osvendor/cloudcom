# Offline signing-policy tests. Run in a disposable pwsh process.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('rustdesk-policy-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $root | Out-Null
try {
    foreach ($dir in 'rustdesk','signing','files') { New-Item -ItemType Directory -Path (Join-Path $root $dir) | Out-Null }
    $hook = Join-Path $root 'rustdesk/Sign-RustDeskStage.ps1'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Sign-RustDeskStage.ps1') -Destination $hook
    Set-Content -LiteralPath (Join-Path $root 'signing/Invoke-ArtifactSigning.ps1') -Value 'param([string[]]$Path)
if ($reject) { throw "Rejected by signer" }
$Path | ForEach-Object { Split-Path $_ -Leaf } | Set-Content -LiteralPath (Join-Path $root "requested")'
    $files = Join-Path $root 'files'
    $names = @('rustdesk.exe','librustdesk.dll','dylib_virtual_display.dll')
    $other = @{Launcher='OSConsultantsRemote.exe'; CustomAction='CustomActions.dll'; Installer='rustdesk-1.5.0.71-x64.msi'}
    foreach ($name in $names + $other.Values + 'vendor.dll') { Set-Content -LiteralPath (Join-Path $files $name) -Value 'fixture' }
    $reject = $false
    $certificate = [pscustomobject]@{Publisher='OS Consultants LLC'}
    $certificate | Add-Member ScriptMethod GetNameInfo {param($type,$issuer) $this.Publisher}
    $signature = [pscustomobject]@{Status='Valid';SignatureType='Authenticode';TimeStamperCertificate=$true;SignerCertificate=$certificate}
    function Get-AuthenticodeSignature {param($LiteralPath) $signature}
    function Expect-Rejected($stage,$target) {
        try { & $hook -Stage $stage -InputPath $target | Out-Null } catch { return }
        throw "Unexpected signing success for $stage"
    }
    $hashes = @(& $hook -Stage Payload -InputPath $files)
    if ($hashes.Count -ne 3 -or (Get-Content (Join-Path $root 'requested')) -join ',' -ne ($names -join ',')) { throw 'Invalid payload selection' }
    foreach ($stage in $other.Keys) { & $hook -Stage $stage -InputPath (Join-Path $files $other[$stage]) | Out-Null }
    Expect-Rejected Launcher (Join-Path $files 'vendor.dll')
    $certificate.Publisher='Other'
    Expect-Rejected Payload $files
    $certificate.Publisher='OS Consultants LLC'
    $signature.TimeStamperCertificate=$null
    Expect-Rejected Payload $files
    $signature.TimeStamperCertificate=$true
    $signature.Status='HashMismatch'
    Expect-Rejected Payload $files
    $signature.Status='Valid'
    $signature.SignatureType='Catalog'
    Expect-Rejected Payload $files
    $signature.SignatureType='Authenticode'
    $reject=$true
    Expect-Rejected Payload $files
    $reject=$false
    Remove-Item -LiteralPath (Join-Path $files $names[0])
    Expect-Rejected Payload $files
    'RustDesk signing policy tests passed'
} finally {
    if ((Split-Path $root -Parent) -eq ([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) -and (Split-Path $root -Leaf) -match '^rustdesk-policy-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
