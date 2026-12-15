# Isolated policy checks. No remote download, MSI, or installed host is used.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/host-recovery.ps1"
function Test-CloudComNoReparsePath {return $true}
function Test-CloudComPrivatePath {return $true}
function Start-Sleep {param($Seconds)}
function Invoke-WebRequest {
    param([switch]$UseBasicParsing,$Uri,$OutFile,$TimeoutSec,$MaximumRedirection,$Headers)
    $script:requests++
    if ($script:requests -le $failures) {throw 'simulated network failure'}
    [IO.File]::WriteAllText($OutFile, 'known')
}
function Assert-Denied($operation) {
    try { & $operation } catch {return}
    throw 'Expected operation to fail'
}
$root=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$oldRoot=$env:ProgramData
try {
    $env:ProgramData=$root
    $folder=Join-Path $root 'CloudCom/ManagedHostUpgrade69'
    [void](New-Item -ItemType Directory $folder)
    $journal=Join-Path $folder 'manual-review.json'
    $file=Join-Path $root 'fixture'
    [IO.File]::WriteAllText($file,'known')
    $hash=(Get-FileHash $file).Hash
    if (Get-HostUpdateHold) {throw 'Clean endpoint held'}
    foreach ($state in 'installer_unsettled','windows_installer_busy','reboot_pending','rollback_requires_review'){
        @{State=$state}|ConvertTo-Json|Set-Content $journal
        if ((Get-HostUpdateHold) -ne $state) {throw 'Missing installer hold'}
    }
    'invalid'|Set-Content $journal
    if ((Get-HostUpdateHold) -ne 'journal_unreadable') {throw 'Unreadable journal accepted'}
    $url='https://example.invalid/test'
    $script:requests=0; $failures=1
    Get-HostUpdatePackage $url $file $hash 'test'
    if ($requests -ne 2) {throw 'Transient failure did not recover'}
    $script:requests=0; $failures=0
    Assert-Denied {Get-HostUpdatePackage $url $file 'wrong' 'test'}
    if ($requests -ne 2) {throw 'Checksum retry was not bounded'}
    $script:requests=0; $failures=3
    Assert-Denied {Get-HostUpdatePackage $url $file $hash 'test'}
    if ($requests -ne 2) {throw 'Network retry was not bounded'}
    'PASS: managed host recovery tests'
} finally {
    $env:ProgramData=$oldRoot
    Remove-Item -LiteralPath $file,$journal -ErrorAction SilentlyContinue
    [IO.Directory]::Delete($folder)
    [IO.Directory]::Delete((Split-Path $folder))
    [IO.Directory]::Delete($root)
}
