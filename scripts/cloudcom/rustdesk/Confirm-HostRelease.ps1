[CmdletBinding()]
param([string]$Path)
$ErrorActionPreference='Stop'
if (!$Path) {
    $temp=New-TemporaryFile
    try {
        $msi=$temp.FullName+'.msi'
        [IO.File]::Move($temp.FullName,$msi)
        Invoke-WebRequest -UseBasicParsing -Uri 'https://breeze.osbmsp.com/api/v1/agents/download/rustdesk/windows/amd64/msi' -MaximumRedirection 0 -TimeoutSec 120 -OutFile $msi
        & $PSCommandPath -Path $msi
    } finally {
        if ($msi -and (Test-Path -LiteralPath $msi)) { Remove-Item -LiteralPath $msi }
    }
    return
}
$pin=Get-Content -LiteralPath "$PSScriptRoot/host-release.json" -Raw | ConvertFrom-Json
if (!(Test-Path -LiteralPath $Path -PathType Leaf) -or (Get-FileHash -LiteralPath $Path).Hash -ne $pin.sha256) {
    throw 'Default host MSI differs from reviewed release'
}
$sig=Get-AuthenticodeSignature -LiteralPath $Path
if ($sig.Status -ne 'Valid' -or !$sig.TimeStamperCertificate -or $sig.SignerCertificate.GetNameInfo('SimpleName',$false) -cne 'OS Consultants LLC') {
    throw 'Invalid signed host release'
}
"Verified signed managed host $($pin.version)"
