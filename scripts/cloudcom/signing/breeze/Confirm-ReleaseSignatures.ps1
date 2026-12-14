[CmdletBinding()]
param(
    [Parameter(Mandatory,ParameterSetName='Paths')][string[]]$Path,
    [Parameter(Mandatory,ParameterSetName='Dist')][string]$Dist,
    [Parameter(Mandatory)][string]$Version
)
$ErrorActionPreference='Stop'
$publisher='OS Consultants LLC'
if ($PSCmdlet.ParameterSetName -eq 'Dist') {
    $Path=@('agent','backup','watchdog','user-helper' | ForEach-Object {Join-Path $Dist "breeze-$_-windows-amd64.exe"})
    $Path+=Join-Path $Dist 'breeze-agent.msi'
}
$verified=@{}
foreach($file in $Path) {
    $item=Get-Item -LiteralPath $file
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Expected an ordinary file'}
    $lock=[IO.File]::Open($item.FullName,'Open','Read','Read')
    try {
        if ($item.Extension -eq '.exe' -and $item.VersionInfo.FileVersion -cne $Version) { throw "Version mismatch: $($item.Name)" }
        $signature=Get-AuthenticodeSignature -LiteralPath $item.FullName
        if ($signature.Status -ne 'Valid' -or $signature.SignatureType -ne 'Authenticode' -or !$signature.TimeStamperCertificate) {
            throw "Missing or invalid timestamped Authenticode signature on $($item.Name)"
        }
        if ($signature.SignerCertificate.GetNameInfo('SimpleName',$false) -cne $publisher) {throw "Unexpected publisher on $($item.Name)"}
        $verified[$item.Name]=(Get-FileHash -InputStream $lock -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($PSCmdlet.ParameterSetName -eq 'Dist' -and $item.Extension -eq '.msi') {
            & "$PSScriptRoot/Read-InstallerPayload.ps1" -Msi $item.FullName -Version $Version -Hashes $verified
        }
    } finally { $lock.Dispose() }
}
if ($PSCmdlet.ParameterSetName -eq 'Dist') {
    $verified | ConvertTo-Json -Compress
}
