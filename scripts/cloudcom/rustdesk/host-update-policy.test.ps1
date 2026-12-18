$ErrorActionPreference='Stop'
. "$PSScriptRoot/host-update-policy.ps1"
$old='B5E885348145403A7A5C10D130DCD45916129D7D9037DE1FDFAF5F831E81B6E7'
$start=[datetime]::UtcNow
foreach($hash in @('unknown','5598CA6F1425AA6ECCDF1812368BE767D2FFCE22C850EE755DAB97E914B43F8F','C148DA5134774B9572E2251DB8A8FB189A91E5DF118E18CC7B63F6426D88E60E')){
    if(Test-HostUpdateDue $hash $start $start.AddDays(2) 'test'){throw 'Unapproved upgrade path'}
}
$previous='C3940276D907A924FD4285F20148CCE079564A0BBCB22DC561B617D0FA3EB3E3'
if(!(Test-HostUpdateDue $previous $start $start.AddDays(2) 'test')){throw 'Signed .70 release skipped'}
$early=0
foreach ($machine in 1..200) {
    if(Test-HostUpdateDue $old $start $start.AddSeconds(-1) "$machine"){throw 'Early rollout'}
    if(!(Test-HostUpdateDue $old $start $start.AddSeconds(7650) "$machine")){throw 'Offline catch-up failed'}
    if(Test-HostUpdateDue $old $start $start.AddHours(1) "$machine"){$early++}
}
if ($early -lt 40 -or $early -gt 160) { throw 'Rollout timing collapsed' }
function Get-CimInstance { [pscustomobject]@{CommandLine=$command} }
function Get-Process { return $null }
foreach ($command in @('rustdesk.exe --cm','rustdesk.exe --cm-no-ui','rustdesk.exe --connect 1','')) {
    if (Test-HostUpdateIdle) {throw 'Busy or uncertain state accepted'}
}
$command='rustdesk.exe --service'
if (!(Test-HostUpdateIdle)) {throw 'Idle host incorrectly held'}
'Host update eligibility checks passed'
if (!(Test-HostReleasePaused '' '26300' '26H2')) {throw 'Unknown edition accepted'}
if (Test-HostReleasePaused 'Core' '26300' '26H2') {throw 'Home rollout unexpectedly held'}
if (Test-HostReleasePaused 'CoreSingleLanguage' '26300' '') {throw 'Home variant unexpectedly held'}
if (Test-HostReleasePaused 'Professional' '26300' '26H2') {throw 'Pro rollout incorrectly held'}
if (Test-HostReleasePaused 'Core' '19045' '22H2') {throw 'Windows 10 incorrectly held'}
