import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const read = name => readFileSync(new URL(name, import.meta.url), 'utf8').replaceAll('\r\n','\n');
const enforce = read('enforce-managed-host.ps1');
const pin = JSON.parse(read('host-release.json'));
const update = read('upgrade-managed-host.ps1');
const helpers = read('host-recovery.ps1')+'\n'+read('host-update-policy.ps1');
function section(text, start, end) {
  const a=text.indexOf(start), b=text.indexOf(end,a+start.length);
  assert(a>=0 && b>a, 'Missing audited policy section '+start);
  return text.slice(a,b);
}

// Input is the existing partner policy. Never ship partner routing values in Git.
export function buildPolicy(current, startUTC) {
  assert.equal(new Date(startUTC).toISOString(), startUTC);
  assert(!current.includes('function Test-HostUpdateDue'), 'Use the original reviewed monitor template, never nest an existing policy');
  const repair=current.startsWith("$Mode='Repair'");
  assert(repair || current.startsWith("$Mode='Probe'"));
  assert(current.includes('$env:BREEZE_PARAM_EXPECTEDORGANIZATIONID'));
  assert(current.includes("/windows/amd64/msi'"));
  assert(current.includes("$msiHash='727E175A37585CBB98232C188F46D221EAD9B0B05B69EFB6D2012969ECFB9E85'"));
  const pins=section(enforce, "    $msiHash='"+pin.sha256.toUpperCase()+"'", '\n}').trim();
  const approved=section(enforce,'function Test-ApprovedPayload','function Test-PrivateRouting');
  const runner=repair ? 'function Invoke-ReviewedUpgrade {\n'+update.replace(/^\. "\$PSScriptRoot.*common\.ps1"$/m,'')+'\n}\n' : '';
  const body=current.replace(section(current,'$msiHash=','$enrollment='),()=>pins+'\n')
    .replace(section(current,'function Test-ApprovedPayload','function Test-PrivateRouting'),()=>approved)
    .replace('function Get-ManagedIssues',()=>"$rolloutStart=[datetimeoffset]::Parse('"+startUTC+"').UtcDateTime\n"+helpers+'\nfunction Get-ManagedIssues')
    .replace('    return $issues.ToArray()',()=>`    $hold=Get-HostUpdateHold
    if ($hold) { $issues.Add("review_required_$hold") }
    elseif (!$issues.Count -and (Test-ExistingHostReady)) { $issues.Add('signed_host_update_due') }
    return $issues.ToArray()`)
    .replace('    if (!$issues.Count) { Write-Output',()=>"    if ($issues -like 'review_required_*') { throw ('Held for review: '+($issues -join ', ')) }\n    if (!$issues.Count) { Write-Output")
    .replace('    $stage=Join-Path $env:ProgramData',()=>`    if ($issues.Count -eq 1 -and $issues[0] -eq 'signed_host_update_due') {
        Invoke-ApprovedHostUpdate
        exit 0
    }
    $stage=Join-Path $env:ProgramData`)
    .replace("function Test-HostUpdateIdle",()=>runner+"function Test-HostUpdateIdle")
    .replace("        $arguments='/i ",()=>"        Assert-HostPublisher $msi\n        $arguments='/i ");
  assert(body.includes('Assert-HostPublisher $msi') && body.includes('Invoke-ApprovedHostUpdate\n        exit 0'));
  assert(!body.includes('$PSScriptRoot'));
  assert.equal(body.includes('function Invoke-ReviewedUpgrade'),repair);
  return body;
}
