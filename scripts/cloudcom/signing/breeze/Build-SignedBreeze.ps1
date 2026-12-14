[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$SourceCommit,
    [Parameter(Mandatory)][string]$OutputRoot,
    [Parameter(Mandatory)][string]$GoExe,
    [Parameter(Mandatory)][string]$WinresExe,
    [Parameter(Mandatory)][string]$WixDirectory,
    [Parameter(Mandatory)][string]$DotnetRoot,
    [Parameter(Mandatory)][string]$PrivateKeyPath
)
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Windows signing host required' }
& "$PSScriptRoot/../../rustdesk/Confirm-HostRelease.ps1"
$root=[IO.Path]::GetFullPath($OutputRoot)
if (Test-Path -LiteralPath $root) { throw 'Select a new external output directory' }
$go=(Get-Item -LiteralPath $GoExe).FullName
$winres=(Get-Item -LiteralPath $WinresExe).FullName
$wix=(Get-Item -LiteralPath (Join-Path $WixDirectory 'wix.exe')).DirectoryName
$key=(Get-Item -LiteralPath $PrivateKeyPath).FullName
$checkout=(Get-Item -LiteralPath "$PSScriptRoot/../../../..").FullName + [IO.Path]::DirectorySeparatorChar
if ($root.StartsWith($checkout,'OrdinalIgnoreCase') -or $key.StartsWith($checkout,'OrdinalIgnoreCase')) {
 throw 'Keep build output and release signing keys outside the checkout'
}
$signer=Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-ArtifactSigning.ps1'
if (!(Test-Path -LiteralPath $signer -PathType Leaf)) { throw 'Missing Artifact Signing wrapper' }
$env:DOTNET_ROOT=(Get-Item -LiteralPath (Join-Path $DotnetRoot 'dotnet.exe')).DirectoryName
$env:DOTNET_ROOT_X64=$env:DOTNET_ROOT
$env:DOTNET_ROLL_FORWARD='Major'
$env:DOTNET_CLI_TELEMETRY_OPTOUT='1'
$env:PATH="$wix;$env:DOTNET_ROOT;$env:PATH"
$env:GOMAXPROCS='1';$env:GOFLAGS='-p=1';$env:GOOS='windows';$env:GOARCH='amd64';$env:CGO_ENABLED='0'
$env:GOWORK='off';$env:GOTOOLCHAIN='local';$env:GOENV='off'
if($env:BREEZE_ALLOWED_HOSTS){throw 'Hosted host restriction present'}
$agent="$root/src-final/agent"; $dist="$root/dist"
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
$archive=Join-Path $root 'source-final.zip'
$source=& node "$PSScriptRoot/release-source.mjs" export $SourceCommit $Version $archive
if ($LASTEXITCODE) {throw 'Git provenance check failed'}
$proof=$source | ConvertFrom-Json
$SourceArchiveSha256=$proof.digest
$UpstreamTag=$proof.upstreamTag
if((Get-FileHash -LiteralPath $archive).Hash -ne $SourceArchiveSha256){throw 'Source changed'}
New-Item -ItemType Directory -Path "$root/src-final" | Out-Null
& tar -xf $archive -C "$root/src-final" agent
if($LASTEXITCODE){throw 'Could not extract agent source'}
$expectedGo=(Select-String -LiteralPath "$agent/go.mod" -Pattern '^go ([0-9.]+)$').Matches.Groups[1].Value
$goVersion=& $go version
if ($LASTEXITCODE -or !$expectedGo -or ($goVersion -split ' ')[2] -ne "go$expectedGo") {throw 'Use the Go version pinned in agent/go.mod'}
New-Item -ItemType Directory -Path $dist | Out-Null
Push-Location "$agent/resources"
try {
 foreach($component in @('agent','backup','watchdog','user-helper')) {
  $a=@('simply','--arch','amd64','--no-suffix','--icon','icon.ico','--file-version',$version,'--product-version',$version,'--product-name',"Breeze RMM $component",'--file-description',"Breeze RMM $component",'--copyright','Copyright (c) Breeze RMM','--original-filename',"breeze-$component.exe",'--out',"../cmd/breeze-$component/rsrc_windows_amd64.syso")
  if($component -in @('agent','user-helper')){$a+=@('--manifest','gui')};if($component -eq 'agent'){$a+='--admin'}
  & $winres @a
  if($LASTEXITCODE){throw 'Resource build failed'}
 }
}finally{Pop-Location}
foreach($component in @('agent','backup','watchdog','user-helper')){
 $flags="-s -w -X main.version=$version";if($component -eq 'user-helper'){$flags+=' -H windowsgui'}
 # Windows PowerShell remoting surfaces normal Go download stderr as errors.
 # Capture it as log text; only the native exit code determines build success.
 $savedPreference=$ErrorActionPreference
 try {
  $ErrorActionPreference='Continue'
  & $go build -C $agent -ldflags $flags -o "$dist/breeze-$component-windows-amd64.exe" "./cmd/breeze-$component" 2>&1 | ForEach-Object { $_.ToString() }
  $buildExit=$LASTEXITCODE
 } finally { $ErrorActionPreference=$savedPreference }
 if($buildExit -ne 0){throw "$component build failed with exit $buildExit"}
 if((Get-Item "$dist/breeze-$component-windows-amd64.exe").VersionInfo.FileVersion -ne $version){throw 'Version resource mismatch'}
 Write-Output "$component built"
}
$executables=@('agent','backup','watchdog','user-helper' | ForEach-Object { Join-Path $dist "breeze-$_-windows-amd64.exe" })
& $signer -Path $executables
& "$PSScriptRoot/Confirm-ReleaseSignatures.ps1" -Version $Version -Path $executables
& "$agent/installer/build-msi.ps1" -Version $version -Edition SelfHost -AgentExePath "$dist/breeze-agent-windows-amd64.exe" -BackupExePath "$dist/breeze-backup-windows-amd64.exe" -WatchdogExePath "$dist/breeze-watchdog-windows-amd64.exe" -UserHelperExePath "$dist/breeze-user-helper-windows-amd64.exe" -OutputPath "$dist/breeze-agent.msi"
if($LASTEXITCODE){throw 'MSI failed'}
& $signer -Path @("$dist/breeze-agent.msi")
& "$PSScriptRoot/Confirm-ReleaseSignatures.ps1" -Version $Version -Dist $dist | Out-Null
$assets=@(Get-ChildItem $dist -File | Where-Object Extension -in @('.exe','.msi') | Sort-Object Name | ForEach-Object {[pscustomobject]@{Name=$_.Name;Size=$_.Length;Sha256=(Get-FileHash $_.FullName).Hash.ToLowerInvariant()}})
if($assets.Count -ne 5){throw 'Expected five assets'}
[pscustomobject]@{Version=$version;SourceCommit=$SourceCommit;SourceIncludesWorkingPatch=$false;SourceArchiveSHA256=(Get-FileHash "$root/source-final.zip").Hash.ToLowerInvariant();UpstreamTag=$UpstreamTag;Edition='SelfHost';Assets=$assets;PlatformAuthenticodeSigned=$true} | ConvertTo-Json -Depth 5 | Set-Content "$dist/build-manifest.json" -Encoding utf8
& node "$PSScriptRoot/package-native.mjs" --execute --dist $dist --output "$root/native-signed" --source-archive $archive --private-key $key --source-commit $SourceCommit --source-sha256 $SourceArchiveSha256 --version $Version --upstream-tag $UpstreamTag
if($LASTEXITCODE){throw 'Signed packaging failed; do not publish'}
'Build and signed packaging complete; not promoted'
