import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const read=name=>readFileSync(new URL(name,import.meta.url),'utf8').replaceAll('\r\n','\n');
function section(text,start,end) {
  const a=text.indexOf(start),b=text.indexOf(end,a+start.length);
  assert(a>=0 && b>a,'Missing policy section '+start);
  return text.slice(a,b);
}

// Upgrade the existing versioned partner policy, preserving bound routing and scope.
export function buildPolicy(current,startUTC) {
  assert.equal(new Date(startUTC).toISOString(),startUTC);
  current=current.replaceAll('\r\n','\n');
  assert(current.includes('$env:BREEZE_PARAM_EXPECTEDORGANIZATIONID'));
  assert(current.includes('function Test-HostUpdateDue'));
  assert(current.includes('function Get-HostUpdateHold'));
  const repair=current.startsWith("$Mode='Repair'");
  assert(repair || current.startsWith("$Mode='Probe'"));
  const enforce=read('enforce-managed-host.ps1');
  const runner=repair?'function Invoke-ReviewedUpgrade {\n'+read('upgrade-managed-host.ps1').replace(/^\. "\$PSScriptRoot.*common\.ps1"$/m,'')+'\n}\n':'';
  const helpers=read('host-recovery.ps1')+'\n'+runner+read('host-update-policy.ps1');
  const body=current
    .replace(section(current,'$msiHash=','$enrollment='),()=>section(enforce,'$msiHash=','$enrollment='))
    .replace(section(current,'function Test-ApprovedPayload','function Test-PrivateRouting'),()=>section(enforce,'function Test-ApprovedPayload','function Test-PrivateRouting'))
    .replace(section(current,'$rolloutStart=','function Get-ManagedIssues'),()=>"$rolloutStart=[datetimeoffset]::Parse('"+startUTC+"').UtcDateTime\n"+helpers+'\n');
  assert(!body.includes('$PSScriptRoot'));
  assert(body.includes('Assert-HostPublisher $msi'));
  assert.equal(body.includes('function Invoke-ReviewedUpgrade'),repair);
  return body;
}
