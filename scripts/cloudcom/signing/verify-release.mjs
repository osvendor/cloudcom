import { createPublicKey, verify, createHash } from 'node:crypto';
import { readFileSync, realpathSync, lstatSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';

const publicKey = createPublicKey({
  key: Buffer.from('MCowBQYDK2VwAyEAcsbSfuhilmrBI28sA9I2SwTDhynxy310erKkXoBlIxY=', 'base64'),
  type: 'spki', format: 'der',
});
const lock = new URL('./windows-release.json', import.meta.url);
const names = ['agent','backup','user-helper','watchdog'].map(c => 'breeze-'+c+'-windows-amd64.exe').concat('breeze-agent.msi').sort();

export function requireSignedWindows(version, receipt = JSON.parse(readFileSync(lock, 'utf8')), directory) {
  assert.match(version, /^\d+\.\d+\.\d+$/);
  const bytes = Buffer.from(receipt.manifest, 'utf8');
  assert(verify(null, bytes, publicKey, Buffer.from(receipt.signature, 'base64')), 'Invalid Windows inventory signature');
  const m = JSON.parse(receipt.manifest);
  assert.equal(m.schemaVersion, 1);
  assert.equal(m.repository, 'osvendor/cloudcom');
  assert.equal(m.release, 'v'+version, 'Windows pin differs from the signed inventory');
  assert.equal(m.provenance.platformAuthenticodeSigned, true);
  assert.match(m.sourceCommit, /^[a-f0-9]{40}$/);
  assert.match(m.provenance.sourceArchiveSha256, /^[a-f0-9]{64}$/);
  assert.deepEqual(m.assets.map(a=>a.name).sort(), names);
  for (const a of m.assets) {
    assert.equal(a.edition, 'self-host');
    assert.equal(a.platformTrust, 'windows-authenticode-required');
    assert.match(a.sha256, /^[a-f0-9]{64}$/);
    assert(Number.isSafeInteger(a.size) && a.size > 0);
    if (directory) {
      const p = join(directory,a.name);
      const stat = lstatSync(p);
      assert(stat.isFile() && stat.size === a.size, 'Unexpected artifact: '+a.name);
      assert.equal(createHash('sha256').update(readFileSync(p)).digest('hex'), a.sha256, a.name);
    }
  }
  return m;
}

export function guardBaseline(baseline, previous) {
  const m = requireSignedWindows(baseline.binariesVersion);
  if (previous) {
    const old = previous.split('.').map(BigInt);
    const next = baseline.binariesVersion.split('.').map(BigInt);
    const i = next.findIndex((n,j)=>n !== old[j]);
    assert(i === -1 || next[i] > old[i], 'Windows release downgrade blocked');
  }
  return m;
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  const read = ref => JSON.parse(ref ? execFileSync('git',['show',ref+':.github/cloudcom-baseline.json'],{encoding:'utf8'}) : readFileSync('.github/cloudcom-baseline.json','utf8'));
  const [source,base] = process.argv.slice(2);
  for (const sha of [source,base].filter(Boolean)) assert.match(sha,/^[a-f0-9]{40}$/);
  const baseline = read(source);
  const m = guardBaseline(baseline,base && !/^0+$/.test(base) ? read(base).binariesVersion : null);
  execFileSync('git',['merge-base','--is-ancestor',m.sourceCommit,source || 'HEAD']);
  console.log('Verified signed Windows release '+m.release);
}
