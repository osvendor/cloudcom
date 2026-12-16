# Policy helpers for the MSI-owned .68/.69/.70 to signed 1.5.5.1 transition.
function Test-HostUpdateIdle {
    $manager=Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" -ErrorAction Stop
    foreach ($process in $manager) {
        if (!$process.CommandLine -or $process.CommandLine -match '(?i)\s--(cm|connect|relay|play)(\s|[-_]|$)') { return $false }
    }
    if (Get-Process msiexec -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 }) { return $false }
    return $true
}
function Test-HostUpdateDue {
    param([string]$Digest,[datetime]$Start,[datetime]$Now,[string]$Machine)
    if ($Digest -notin @('B5E885348145403A7A5C10D130DCD45916129D7D9037DE1FDFAF5F831E81B6E7','C148DA5134774B9572E2251DB8A8FB189A91E5DF118E18CC7B63F6426D88E60E','C3940276D907A924FD4285F20148CCE079564A0BBCB22DC561B617D0FA3EB3E3')) {return $false}
    $hash=[Security.Cryptography.SHA256]::Create()
    try { $slot=$hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Machine))[0] }
    finally { $hash.Dispose() }
    return $Now -ge $Start.AddSeconds(30*$slot)
}
function Test-HostReleasePaused([string]$Edition,[string]$Build,[string]$Display) {
    if (!$Edition -or !$Build) {return $true}
    # Owner authorized this release without an edition canary. Journals still hold unsafe retries.
    return $false
}
function Test-HostUpgradePermitted {
    $os=Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    $display=if ($os.PSObject.Properties['DisplayVersion']) {$os.DisplayVersion} else {''}
    return !(Test-HostReleasePaused $os.EditionID $os.CurrentBuildNumber $display)
}
function Test-ExistingHostReady {
    if (!(Test-Path -LiteralPath $dll -PathType Leaf)) {return $false}
    if (!(Test-HostUpdateDue (Get-FileHash -LiteralPath $dll).Hash $rolloutStart ([datetime]::UtcNow) ($ExpectedOrganizationId.ToString()+'/'+$env:COMPUTERNAME))) {return $false}
    if (!(Test-HostUpgradePermitted)) {return $false}
    $agent=Get-Service -Name BreezeAgent -ErrorAction Stop
    if ($agent.Status -ne 'Running') {return $false}
    $agentProcess=Get-CimInstance Win32_Service -Filter "Name='BreezeAgent'" -ErrorAction Stop
    if (!$agentProcess.ProcessId) {return $false}
    $agentPath=(Get-Process -Id $agentProcess.ProcessId -ErrorAction Stop).Path
    if (!$agentPath -or !(Test-CloudComNoReparsePath $agentPath)) {return $false}
    $signature=Get-AuthenticodeSignature -LiteralPath $agentPath
    if ($signature.Status -ne 'Valid' -or !$signature.TimeStamperCertificate -or $signature.SignerCertificate.GetNameInfo('SimpleName',$false) -cne 'OS Consultants LLC') {return $false}
    return (Test-HostUpdateIdle)
}
function Assert-HostPublisher([string]$File) {
    $sig=Get-AuthenticodeSignature -LiteralPath $File
    if ($sig.Status -ne 'Valid' -or !$sig.TimeStamperCertificate -or $sig.SignerCertificate.GetNameInfo('SimpleName',$false) -cne 'OS Consultants LLC') { throw 'Expected timestamped OS Consultants LLC signature.' }
}
function Invoke-ApprovedHostUpdate {
    $folder=Join-Path $env:ProgramData 'CloudCom\ManagedHostUpdates\1.5.5.1'
    Set-CloudComPrivateDirectory $folder
    $marker=Join-Path $folder 'started.json'
    if (Test-Path -LiteralPath $marker) {throw 'Previous signed update needs review.'}
    $incoming=Join-Path $folder 'incoming.msi'
    $prior=Join-Path $folder 'rollback.msi'
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $previous=switch ((Get-FileHash -LiteralPath $dll).Hash) {
     'B5E885348145403A7A5C10D130DCD45916129D7D9037DE1FDFAF5F831E81B6E7' {@{Version='1.5.0.68';Hash='727E175A37585CBB98232C188F46D221EAD9B0B05B69EFB6D2012969ECFB9E85'}}
     'C148DA5134774B9572E2251DB8A8FB189A91E5DF118E18CC7B63F6426D88E60E' {@{Version='1.5.0.69';Hash='B8232E4E6DF3FC11AC2877EBA9E4FC753B2B61891B48B4145791AECB6205A211'}}
     'C3940276D907A924FD4285F20148CCE079564A0BBCB22DC561B617D0FA3EB3E3' {@{Version='1.5.0.70';Hash='7B808D7770F3041D3801A8595CC53365CDCA7E1B93310EA8CE70A24302946AA2'}}
     default {throw 'Unapproved prior host payload.'}
    }
    foreach ($item in @(@{File=$incoming;Suffix='';Hash=$msiHash},@{File=$prior;Suffix=('/'+$previous.Version);Hash=$previous.Hash})) {
        Get-HostUpdatePackage ($InstallerUrl.AbsoluteUri+$item.Suffix) $item.File $item.Hash 'checksum-pinned managed MSI'
    }
    Assert-HostPublisher $incoming
    if (!(Test-HostUpgradePermitted)) {throw 'Upgrade paused for this Windows edition.'}
    if (!(Test-HostUpdateIdle)) {throw 'Host is busy. Defer update.'}
    Invoke-ReviewedUpgrade -AllowedComputerName $env:COMPUTERNAME -ExpectedOrganizationId $ExpectedOrganizationId -InstallerPath $incoming -RollbackInstallerPath $prior -InstallerSha256 $msiHash -NewExecutableSha256 $exeHash -NewLibrarySha256 $dllHash -InstallerTimeoutSeconds 300 -AttemptMarker $marker
}
