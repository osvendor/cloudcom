[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Payload','Launcher','CustomAction','Installer')][string]$Stage,
    [Parameter(Mandatory)][string]$InputPath
)
$ErrorActionPreference = 'Stop'
$item = Get-Item -LiteralPath $InputPath
if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Refusing redirected input.' }
if ($Stage -eq 'Payload') {
    if (!$item.PSIsContainer) { throw 'Expected a private staging directory.' }
    # Sign only our own binaries. Preserve third-party plugins and drivers byte for byte.
    $targets = foreach ($name in 'rustdesk.exe','librustdesk.dll','dylib_virtual_display.dll') {
        Get-Item -LiteralPath (Join-Path $item.FullName $name)
    }
} else {
    $pattern = @{
        Launcher = '^OSConsultantsRemote\.exe$'
        CustomAction = '^CustomActions\.dll$'
        Installer = '^(OS-Consultants-Remote-Access-\d+\.\d+\.\d+|rustdesk-\d+\.\d+\.\d+\.\d+)-x64\.msi$'
    }[$Stage]
    if ($item.Name -notmatch $pattern) { throw 'Unexpected release filename.' }
    $targets = @($item)
}
foreach ($file in $targets) {
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or !$file.Length) {
        throw "Invalid release file $($file.Name)"
    }
}
$wrapper = Join-Path (Split-Path -Parent $PSScriptRoot) 'signing/Invoke-ArtifactSigning.ps1'
& $wrapper -Path @($targets.FullName) | Out-Host
if (!$?) { throw 'Signing failed.' }
foreach ($file in $targets) {
    $sig = Get-AuthenticodeSignature -LiteralPath $file.FullName
    if ($sig.Status -ne 'Valid' -or $sig.SignatureType -ne 'Authenticode' -or !$sig.TimeStamperCertificate -or
        $sig.SignerCertificate.GetNameInfo('SimpleName',$false) -cne 'OS Consultants LLC') {
        throw "Unexpected publisher, unsigned file or missing timestamp on $($file.Name)"
    }
    Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256
}
