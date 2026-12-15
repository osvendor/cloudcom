# Policy helpers for the reviewed, MSI-owned .68 to signed .70 transition.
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
    if ($Digest -ine 'B5E885348145403A7A5C10D130DCD45916129D7D9037DE1FDFAF5F831E81B6E7') {return $false}
    $hash=[Security.Cryptography.SHA256]::Create()
    try { $slot=$hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Machine))[0] }
    finally { $hash.Dispose() }
    return $Now -ge $Start.AddSeconds(30*$slot)
}
function Test-HostReleasePaused([string]$Edition,[string]$Build,[string]$Display) {
    if (!$Edition -or !$Build) {return $true}
    return ($Edition -match '^(Core|Home)' -and ($Build -eq '26300' -or $Display -eq '26H2'))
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
    $folder=Join-Path $env:ProgramData 'CloudCom\ManagedHostUpdates\1.5.0.70'
    Set-CloudComPrivateDirectory $folder
    $marker=Join-Path $folder 'started.json'
    if (Test-Path -LiteralPath $marker) {throw 'Previous signed update needs review.'}
    $incoming=Join-Path $folder 'incoming.msi'
    $prior=Join-Path $folder 'rollback.msi'
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    foreach ($item in @(@{File=$incoming;Suffix='';Hash=$msiHash},@{File=$prior;Suffix='/1.5.0.68';Hash='727E175A37585CBB98232C188F46D221EAD9B0B05B69EFB6D2012969ECFB9E85'})) {
        $role=if ($item.Suffix) {'rollback .68'} else {'signed .70'}
        Get-HostUpdatePackage ($InstallerUrl.AbsoluteUri+$item.Suffix) $item.File $item.Hash $role
    }
    Assert-HostPublisher $incoming
    if (!(Test-HostUpgradePermitted)) {throw 'Upgrade paused for this Windows edition.'}
    if (!(Test-HostUpdateIdle)) {throw 'Host is busy. Defer update.'}
    Invoke-ReviewedUpgrade -AllowedComputerName $env:COMPUTERNAME -ExpectedOrganizationId $ExpectedOrganizationId -InstallerPath $incoming -RollbackInstallerPath $prior -InstallerSha256 $msiHash -NewExecutableSha256 $exeHash -NewLibrarySha256 $dllHash -InstallerTimeoutSeconds 300 -AttemptMarker $marker
}
