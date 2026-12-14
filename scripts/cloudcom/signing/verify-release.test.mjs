import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { guardBaseline, requireSignedWindows } from './verify-release.mjs';
import { releaseVersions } from '../../release/cloudcom-release-versions.mjs';

const read = p => readFileSync(new URL(p, import.meta.url), 'utf8');
const receipt = JSON.parse(read('./windows-release.json'));
const baseline = JSON.parse(read('../../../.github/cloudcom-baseline.json'));
const v = baseline.binariesVersion;
test('server-only updates preserve the independently signed Windows release', () => {
  const m = guardBaseline(baseline, v);
  assert.equal(m.assets.length, 5);
  assert.equal(releaseVersions({...baseline, tag:'v999.0.0',forkVersion:'999.0.5'}).binaries_version,v);
  assert.throws(()=>guardBaseline({...baseline,binariesVersion:'0.0.0'}));
  assert.throws(()=>guardBaseline(baseline,'999.0.1'),/downgrade/);
});
test('tampered trust labels, assets, and signatures fail before use',()=>{
  const m=JSON.parse(receipt.manifest);
  for(const mutate of [x=>x.assets.pop(), x=>x.assets[0].platformTrust='none', x=>x.provenance.platformAuthenticodeSigned=false]){
    const copy=structuredClone(m);
    mutate(copy);
    assert.throws(()=>requireSignedWindows(v,{...receipt,manifest:JSON.stringify(copy)}),/signature/);
  }
  assert.throws(()=>requireSignedWindows(v,{...receipt,signature:''}),/signature/);
});
test('unchanged manifest cannot authorize different bytes of the same size',t=>{
  const dir=mkdtempSync(join(tmpdir(),'cloudcom-signature-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const asset=JSON.parse(receipt.manifest).assets[0];
  writeFileSync(join(dir,asset.name),Buffer.alloc(asset.size));
  assert.throws(()=>requireSignedWindows(v,receipt,dir),/breeze-/);
});
test('release workflows still invoke the mandatory verifier',()=>{
  for(const workflow of ['cloudcom-ci','cloudcom-candidate']){
    const yaml=read('../../../.github/workflows/'+workflow+'.yml');
    assert.match(yaml,/^ +node scripts\/cloudcom\/signing\/verify-release\.mjs "/m);
  }
});
