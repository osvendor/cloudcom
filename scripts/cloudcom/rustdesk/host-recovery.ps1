function Get-HostUpdateHold {
    $journal=Join-Path $env:ProgramData 'CloudCom\ManagedHostUpgrade69\manual-review.json'
    if (Test-Path -LiteralPath $journal) {
        if (!(Test-CloudComNoReparsePath $journal) -or !(Test-CloudComPrivatePath $journal)) {return 'journal_untrusted'}
        try { $state=(Get-Content -LiteralPath $journal -Raw | ConvertFrom-Json).State }
        catch {return 'journal_unreadable'}
        if ($state -in @('installer_unsettled','windows_installer_busy','reboot_pending','rollback_requires_review')) {return $state}
        return 'journal_unknown'
    }
    $previous=Join-Path $env:ProgramData 'CloudCom\ManagedHostUpdates\1.5.0.70\started.json'
    if (Test-Path -LiteralPath $previous) {
        if (!(Test-CloudComNoReparsePath $previous) -or !(Test-CloudComPrivatePath $previous)) {return 'previous_marker_untrusted'}
        if (!(Test-Path -LiteralPath $dll -PathType Leaf) -or !(Test-CloudComNoReparsePath $dll) -or
            (Get-FileHash -LiteralPath $dll).Hash -notin @('C3940276D907A924FD4285F20148CCE079564A0BBCB22DC561B617D0FA3EB3E3',$dllHash)) {return 'previous_attempt_unverified'}
    }
    foreach ($version in '1.5.5.1','1.5.5.2') {
        $marker=Join-Path $env:ProgramData "CloudCom\ManagedHostUpdates\$version\started.json"
        if (Test-Path -LiteralPath $marker) {
            if (!(Test-CloudComNoReparsePath $marker) -or !(Test-CloudComPrivatePath $marker)) {return 'previous_marker_untrusted'}
            if (!(Test-Path -LiteralPath $dll -PathType Leaf) -or !(Test-CloudComNoReparsePath $dll) -or (Get-FileHash -LiteralPath $dll).Hash -ne $dllHash) {return 'previous_attempt_unverified'}
        }
    }
}
function Get-HostUpdatePackage {
    param([uri]$Url,[string]$File,[string]$Expected,[string]$Role)
    for ($tryNumber=1;$tryNumber -le 2;$tryNumber++) {
        if ((Test-Path -LiteralPath $File) -and !(Test-CloudComNoReparsePath $File)) {throw 'Redirected installer path'}
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $File -TimeoutSec 75 -MaximumRedirection 0 -Headers @{'Cache-Control'='no-cache'}
        } catch {
            if ($tryNumber -eq 2) { throw "Download failed for $Role after two attempts." }
            Start-Sleep -Seconds 12
            continue
        }
        if (!(Test-CloudComNoReparsePath $File)) {throw 'Redirected installer download'}
        if ((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -eq $Expected) {return}
        if ($tryNumber -eq 2) { throw "Checksum mismatch for $Role after two downloads. No installation attempted." }
        Start-Sleep -Seconds 12
    }
}
