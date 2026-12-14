[CmdletBinding()]
param([Parameter(Mandatory)][string[]]$Path)
$ErrorActionPreference='Stop'
$publisher='OS Consultants LLC'
if($env:CLOUDCOM_SIGNING_PUBLISHER -and $env:CLOUDCOM_SIGNING_PUBLISHER -ne $publisher){throw 'Publisher mismatch'}
$tools=$env:CLOUDCOM_SIGNING_TOOLS
if(!$tools){throw 'Set CLOUDCOM_SIGNING_TOOLS to the trusted Windows signing tool directory'}
$previousPath,$previousRoot,$previousX64=$env:PATH,$env:DOTNET_ROOT,$env:DOTNET_ROOT_X64
try {
if(Test-Path "$tools\dotnet\dotnet.exe"){$env:DOTNET_ROOT="$tools\dotnet";$env:DOTNET_ROOT_X64=$env:DOTNET_ROOT}
$cliDir=Join-Path $tools 'az\bin'
if(Test-Path "$cliDir\az.cmd"){$env:PATH="$cliDir;$env:PATH"}
if([string]::IsNullOrWhiteSpace($publisher)){throw 'Verified publisher required'}
$tool=$env:CLOUDCOM_SIGNTOOL
$dlib=$env:CLOUDCOM_SIGNING_DLIB
if(!$tool){$tool=Join-Path $tools 'microsoft.windows.sdk.buildtools\bin\10.0.28000.0\x64\signtool.exe'}
if(!$dlib){$dlib=Join-Path $tools 'microsoft.trusted.signing.client\bin\x64\Azure.CodeSigning.Dlib.dll'}
foreach($binary in @($tool,$dlib)){
 if(!$binary -or !(Test-Path -LiteralPath $binary -PathType Leaf)){throw 'Missing Microsoft signing tools'}
 $sig=Get-AuthenticodeSignature -LiteralPath $binary
 if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation,'){throw 'Untrusted signing tool'}
}

$metadata=Join-Path $tools 'metadata.json'
$config=Get-Content -LiteralPath $metadata -Raw | ConvertFrom-Json
if($config.Endpoint -ne 'https://eus.codesigning.azure.net' -or $config.CodeSigningAccountName -ne 'osconsultants-signing' -or $config.CertificateProfileName -ne 'osconsultants-public'){throw 'Unexpected Azure signing profile'}
$files=foreach($p in $Path){
 $f=Get-Item -LiteralPath $p
 if($f.Extension -notin '.exe','.dll','.msi' -or $f.Attributes -band [IO.FileAttributes]::ReparsePoint -or (Get-AuthenticodeSignature -LiteralPath $f.FullName).Status -ne 'NotSigned'){throw "Expected unsigned release file: $p"}
 $f.FullName
}
foreach($file in $files){
 & $tool sign /fd SHA256 /tr http://timestamp.acs.microsoft.com /td SHA256 /dlib $dlib /dmdf $metadata $file
 if($LASTEXITCODE -ne 0){throw "Signing failed: $file"}
 & $tool verify /pa /all /tw $file
 if($LASTEXITCODE -ne 0){throw "Verification failed: $file"}
 $s=Get-AuthenticodeSignature -LiteralPath $file
 if($s.Status -ne 'Valid' -or !$s.TimeStamperCertificate -or $s.SignerCertificate.GetNameInfo('SimpleName',$false) -ne $publisher){throw "Unexpected publisher or timestamp: $file"}
}
} finally {
 $env:PATH=$previousPath
 $env:DOTNET_ROOT=$previousRoot
 $env:DOTNET_ROOT_X64=$previousX64
}
