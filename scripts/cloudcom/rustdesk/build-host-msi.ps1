# Package the reviewed managed-host MSI layout. No endpoint installation here.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceMsi,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$SourceSha256,
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+\.\d+$')][string]$Version,
    [Parameter(Mandatory)][string]$DtfDirectory
)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath($Destination)
if(Test-Path -LiteralPath $root){throw 'Use only a fresh destination for an unpublished build'}
$inputMsi=Get-Item -LiteralPath $SourceMsi
if ($inputMsi.Extension -ne '.msi' -or ($inputMsi.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Expected a local MSI'}
New-Item -ItemType Directory -Path $root | Out-Null
$original=Join-Path $root 'unsigned-input.msi'
Copy-Item -LiteralPath $inputMsi.FullName -Destination $original
if ((Get-FileHash -LiteralPath $original).Hash -ne $SourceSha256 -or (Get-AuthenticodeSignature -LiteralPath $original).Status -ne 'NotSigned') {
    throw 'Expected a reviewed unsigned managed host installer matching the supplied checksum.'
}
# Pin WiX DTF 4.0.6 before loading assemblies into the signing process.
$assemblies=[ordered]@{
    'WixToolset.Dtf.WindowsInstaller'='1BE83275AB8B27146D47AD5BC56F5C9D38DA42043B54FFF0EF588013FC26EBA0'
    'WixToolset.Dtf.Compression'='D94C7129F100B1831F79ACF792F3C190B7FC65AC7CD8D8B93D87C4A573512240'
    'WixToolset.Dtf.Compression.Cab'='911B50F7555BB25E76F496FC845C361C806FBF21D6530F61769D8032F90D78BF'
}
foreach($pkg in $assemblies.Keys){
    $dll=Join-Path $DtfDirectory "$pkg\lib\netstandard2.0\$pkg.dll"
    if((Get-FileHash -LiteralPath $dll).Hash -ne $assemblies[$pkg]){throw "Untrusted DTF assembly $pkg"}
    Add-Type -LiteralPath $dll
}
$hook=Join-Path $PSScriptRoot 'Sign-RustDeskStage.ps1'
$msi="$root\rustdesk-$Version-x64.msi"
function Get-Blob($sql,$dest) {
 $v=$db.OpenView($sql)
 $v.Execute()
 $r=$v.Fetch()
 $r.GetStream(1,$dest)
 $r.Dispose()
 $v.Dispose()
}
function Read-HostPayload(){
 $v=$db.OpenView('SELECT File,FileName,FileSize,Sequence,Version FROM File ORDER BY Sequence')
 $v.Execute()
 while($r=$v.Fetch()){
  [pscustomobject]@{Id=$r[1];Name=($r[2].Split('|')[-1]);Length=$r[3];Sequence=$r[4];Version=$r[5]}
  $r.Dispose()
 }
 $v.Dispose()
}
function Require-Hash($file,$expected){
 if((Get-FileHash -LiteralPath $file).Hash -ne $expected){throw "Hash mismatch $file"}
}
$db=[WixToolset.Dtf.WindowsInstaller.Database]::new($original,[WixToolset.Dtf.WindowsInstaller.DatabaseOpenMode]::ReadOnly)
$upgradeCode=$db.ExecuteScalar("SELECT Value FROM Property WHERE Property='UpgradeCode'")
if ($upgradeCode.Trim('{}') -ine 'd3dc41e3-3c37-5d52-bb47-f6673705c01b') {throw 'Wrong host product family'}
$sourceVersion=$db.ExecuteScalar("SELECT Value FROM Property WHERE Property='ProductVersion'")
if ([version]$Version -le [version]$sourceVersion -or [version]$Version -le [version]'1.5.0.70') {throw 'Use a fresh version newer than the input and the signed host baseline'}
$items=@(Read-HostPayload)
foreach ($name in 'RustDesk.exe','librustdesk.dll','dylib_virtual_display.dll') {
    if (@($items | Where-Object Name -eq $name).Count -ne 1) {throw "Expected one $name"}
}
foreach ($item in $items) {
    if ($item.Id -notmatch '^[A-Za-z_][A-Za-z0-9_.]*$') {throw 'Unexpected MSI file identifier'}
}
if($items.Count -ne 98){throw 'Bad payload count'}
Get-Blob 'SELECT Data FROM _Streams WHERE Name=''cab1.cab''' "$root\original.cab"
Get-Blob 'SELECT Data FROM Binary WHERE Name=''Custom_Actions_Dll''' "$root\CustomActions.dll"
$db.Dispose()
$cab=[WixToolset.Dtf.Compression.Cab.CabInfo]::new("$root\original.cab")
$cab.Unpack("$root\files")
New-Item "$root\payload" -ItemType Directory | Out-Null
foreach($i in $items){
 $f=Get-Item -LiteralPath "$root\files\$($i.Id)"
 if($f.Length -ne $i.Length){throw 'Cabinet size mismatch'}
 if($i.Name -in 'RustDesk.exe','librustdesk.dll','dylib_virtual_display.dll'){Copy-Item -LiteralPath $f.FullName -Destination "$root\payload\$($i.Name)"}
}
$items|ConvertTo-Json|Set-Content "$root\source-inventory.json"
Get-ChildItem "$root\payload\*","$root\CustomActions.dll" | ForEach-Object { $_.Name; (Get-AuthenticodeSignature $_.FullName).Status }
& $hook -Stage Payload -InputPath "$root\payload"
& $hook -Stage CustomAction -InputPath "$root\CustomActions.dll"

function Confirm-SignedFile($file){
 $sig=Get-AuthenticodeSignature -LiteralPath $file
 if($sig.Status -ne 'Valid' -or !$sig.TimeStamperCertificate -or $sig.SignerCertificate.GetNameInfo('SimpleName',$false) -ne 'OS Consultants LLC'){throw "Invalid signature $file"}
}

$selected=@($items | Where-Object {$_.Name -in 'RustDesk.exe','librustdesk.dll','dylib_virtual_display.dll'})
if($selected.Count -ne 3){throw 'Unexpected payload selection'}
Confirm-SignedFile "$root\CustomActions.dll"
foreach($i in $selected){
 Confirm-SignedFile "$root\payload\$($i.Name)"
 Copy-Item -LiteralPath "$root\payload\$($i.Name)" -Destination "$root\files\$($i.Id)" -Force
}
$cab=[WixToolset.Dtf.Compression.Cab.CabInfo]::new("$root\signed.cab")
$cab.PackFiles("$root\files",[string[]]$items.Id,[string[]]$items.Id)
if(Test-Path $msi){throw 'Output already exists'}
Require-Hash $original $SourceSha256
Copy-Item -LiteralPath $original -Destination $msi
$db=[WixToolset.Dtf.WindowsInstaller.Database]::new($msi,[WixToolset.Dtf.WindowsInstaller.DatabaseOpenMode]::Transact)
try{
 function Set-MsiBlob($query,$file){
  $rec=[WixToolset.Dtf.WindowsInstaller.Record]::new(1)
  $rec.SetStream(1,$file)
  $db.Execute($query,$rec)
  $rec.Dispose()
 }
 Set-MsiBlob "UPDATE _Streams SET Data=? WHERE Name='cab1.cab'" "$root\signed.cab"
 Set-MsiBlob "UPDATE Binary SET Data=? WHERE Name='Custom_Actions_Dll'" "$root\CustomActions.dll"
 function Edit-Row($sql,$values) {
  $v=$db.OpenView($sql)
  $v.Execute()
  $rec=$v.Fetch()
  if(!$rec){throw "Missing row $sql"}
  foreach($k in $values.Keys){$rec[[int]$k]=$values[$k]}
  $v.Modify([WixToolset.Dtf.WindowsInstaller.ViewModifyMode]::Update,$rec)
  $rec.Dispose()
  $v.Dispose()
 }
 foreach($i in $selected){
  $file="$root\files\$($i.Id)"
  Edit-Row "SELECT * FROM ``File`` WHERE ``File``='$($i.Id)'" @{4=[int](Get-Item $file).Length}
  if(!$i.Version){
   $hash=[int[]]::new(4)
   [WixToolset.Dtf.WindowsInstaller.Installer]::GetFileHash($file,$hash)
   Edit-Row "SELECT * FROM MsiFileHash WHERE File_='$($i.Id)'" @{3=$hash[0];4=$hash[1];5=$hash[2];6=$hash[3]}
  }
 }
 $code=[guid]::NewGuid().ToString('B').ToUpperInvariant()
 Edit-Row "SELECT * FROM Property WHERE Property='ProductCode'" @{2=$code}
 Edit-Row "SELECT * FROM Property WHERE Property='ProductVersion'" @{2=$Version}
 foreach($action in @('WIX_UPGRADE_DETECTED','WIX_DOWNGRADE_DETECTED')){
  $v=$db.OpenView("SELECT * FROM Upgrade WHERE ActionProperty='$action'")
  $v.Execute()
  $r=$v.Fetch()
  if(!$r){throw 'Missing upgrade row'}
  $v.Modify([WixToolset.Dtf.WindowsInstaller.ViewModifyMode]::Delete,$r)
  if($action -eq 'WIX_UPGRADE_DETECTED'){$r[3]=$Version}else{$r[2]=$Version}
  $v.Modify([WixToolset.Dtf.WindowsInstaller.ViewModifyMode]::Insert,$r)
  $r.Dispose()
  $v.Dispose()
 }
 $db.SummaryInfo.RevisionNumber=[guid]::NewGuid().ToString('B').ToUpperInvariant()

 $db.Commit()
}finally{$db.Dispose()}

& $hook -Stage Installer -InputPath $msi

$eDir=Join-Path $root ('verify-'+[guid]::NewGuid().ToString('N'))
New-Item $eDir -ItemType Directory|Out-Null
$db=[WixToolset.Dtf.WindowsInstaller.Database]::new($msi,[WixToolset.Dtf.WindowsInstaller.DatabaseOpenMode]::ReadOnly)
Get-Blob 'SELECT Data FROM _Streams WHERE Name=''cab1.cab''' "$eDir\cab1.cab"
Get-Blob 'SELECT Data FROM Binary WHERE Name=''Custom_Actions_Dll''' "$eDir\CustomActions.dll"
Require-Hash "$eDir\CustomActions.dll" (Get-FileHash "$root\CustomActions.dll").Hash
Require-Hash "$eDir\cab1.cab" (Get-FileHash "$root\signed.cab").Hash
$cab=[WixToolset.Dtf.Compression.Cab.CabInfo]::new("$eDir\cab1.cab")
$cab.Unpack("$eDir\files")
$cab0=[WixToolset.Dtf.Compression.Cab.CabInfo]::new("$root\original.cab")
$cab0.Unpack("$eDir\old")
$records=@(Read-HostPayload)
if($records.Count -ne 98 -or (Get-ChildItem "$eDir\files").Count -ne 98){throw 'Wrong payload count'}
foreach($i in $records){
 $f=Get-Item "$eDir\files\$($i.Id)"
 if($i.Length -ne $f.Length){throw "Bad length $($i.Name)"}
 if($i.Name -in 'RustDesk.exe','librustdesk.dll','dylib_virtual_display.dll'){
  Require-Hash $f.FullName (Get-FileHash "$root\payload\$($i.Name)").Hash
  if(!$i.Version){
   $hash=[int[]]::new(4)
   [WixToolset.Dtf.WindowsInstaller.Installer]::GetFileHash($f.FullName,$hash)
   $r=$db.ExecuteQuery("SELECT HashPart1,HashPart2,HashPart3,HashPart4 FROM MsiFileHash WHERE File_='$($i.Id)'")
   if(($r -join ',') -ne ($hash -join ',')){throw 'MSI file hash mismatch'}
  }
 }else{
  Require-Hash $f.FullName (Get-FileHash "$eDir\old\$($i.Id)").Hash
 }
}
if ($db.ExecuteScalar("SELECT Value FROM Property WHERE Property='ProductVersion'") -ne $Version -or
    $db.ExecuteScalar("SELECT Value FROM Property WHERE Property='UpgradeCode'") -ne $upgradeCode -or
    $db.ExecuteScalar("SELECT Value FROM Property WHERE Property='ProductCode'") -ne $code) {throw 'Unexpected signed host MSI metadata'}
$db.ExecuteQuery('SELECT * FROM Upgrade')
$db.SummaryInfo.RevisionNumber
$db.Dispose()

$proof=foreach($p in @($msi,"$root\payload\RustDesk.exe","$root\payload\librustdesk.dll","$root\payload\dylib_virtual_display.dll","$eDir\CustomActions.dll")){
 $sig=Get-AuthenticodeSignature $p
 if($sig.Status -ne 'Valid' -or !$sig.TimeStamperCertificate -or $sig.SignerCertificate.GetNameInfo('SimpleName',$false) -ne 'OS Consultants LLC'){throw "Invalid signature $p"}
 [pscustomobject]@{File=(Split-Path $p -Leaf);SHA256=(Get-FileHash $p).Hash;Signer=$sig.SignerCertificate.Subject;Thumbprint=$sig.SignerCertificate.Thumbprint;TimestampIssuer=$sig.TimeStamperCertificate.Subject}
}
[ordered]@{SourceMsi=(Get-FileHash $original).Hash;SourceRelease=$sourceVersion;MsiVersion=$Version;OriginalEmbeddedFileVersion=($selected|Where-Object Name -eq 'RustDesk.exe').Version;PayloadCount=98;UnchangedFiles=95;SignedFiles=$proof;EndpointAcceptance='Pending'} | ConvertTo-Json -Depth 5 | Set-Content "$root\host-signature-evidence.json"
$proof | ForEach-Object { $_.File+' '+$_.SHA256 }
