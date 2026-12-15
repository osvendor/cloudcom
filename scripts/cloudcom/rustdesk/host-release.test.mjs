import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {buildPolicy} from './build-host-policy.mjs';
const read = p => readFileSync(new URL(p,import.meta.url),'utf8').replaceAll('\r\n','\n');
const pin=JSON.parse(read('host-release.json'));
test('signed host is checked alongside the agent before packaging and on promotion',()=>{
  for(const path of ['../signing/breeze/Build-SignedBreeze.ps1','../signing/record-promotion.mjs']) {
    assert.match(read(path),/rustdesk\/Confirm-HostRelease\.ps1/);
  }
  assert.match(pin.sha256,/^[a-f0-9]{64}$/);
  assert(read('install-managed-endpoint.ps1').includes("$HostVersion='"+pin.version+"'"));
  for(const file of ['install-managed-endpoint.ps1','upgrade-managed-host.ps1','enforce-managed-host.ps1']){
    assert(read(file).includes(pin.sha256.toUpperCase()));
  }
});
test('policy retains organization binding and only embeds the upgrader in repair',()=>{
  const template=read('enforce-managed-host.ps1');
  const legacy=template.slice(template.indexOf('Assert-CloudComTarget')).replace(/# Require signed stable[\s\S]*?\n}\n/,'');
  for(const role of ['Probe','Repair']){
    const input="$Mode='"+role+"'\n$ExpectedOrganizationId=$env:BREEZE_PARAM_EXPECTEDORGANIZATIONID\n$InstallerUrl=[uri]'https://example.test/windows/amd64/msi'\n"+legacy;
    const date=new Date(0).toISOString();
    const result=buildPolicy(input,date);
    assert(result.includes('$env:BREEZE_PARAM_EXPECTEDORGANIZATIONID'));
    assert(result.includes('signed_host_update_due'));
    assert(result.includes('review_required_$hold'));
    assert(result.includes('Get-HostUpdatePackage ($InstallerUrl.AbsoluteUri'));
    const guard=result.indexOf("throw ('Held for review:");
    assert(guard>0 && guard<result.indexOf('    Invoke-ApprovedHostUpdate\n'));
    assert(!result.includes("}\\n    if"));
    if (role==='Repair') {
      assert(result.indexOf('Assert-UpgradeMsiOwned $oldMetadata.ProductCode') < result.indexOf('New-Item -ItemType File -Path $AttemptMarker'));
      assert(result.includes("$enrollmentLock=[IO.File]::Open($enrollment,'Open','Read','Read')"));
      assert(result.includes('$enrollmentLock.Dispose()'));
      assert(!result.includes('-Destination $enrollment'));
    }
    assert.equal(result.includes('Assert-UpgradeMsiOwned'),role==='Repair');
    assert(result.includes('Assert-HostPublisher $msi'));
    assert.throws(()=>buildPolicy(result,date));
    assert.throws(()=>buildPolicy(input.replace('BREEZE_PARAM_EXPECTEDORGANIZATIONID','other'),date));
  }
});
