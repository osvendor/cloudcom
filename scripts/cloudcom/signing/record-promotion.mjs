import { readFileSync,writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { resolve, join } from 'node:path';
import { execFileSync } from 'node:child_process';
import { requireSignedWindows } from './verify-release.mjs';
import { releaseVersions } from '../../release/cloudcom-release-versions.mjs';
import assert from 'node:assert/strict';

// Run on the release workstation after the guarded promotion has succeeded.
const [folder, promotionFile] = process.argv.slice(2);
assert(folder && promotionFile, 'Pass the packaged fleet directory and production promotion.json');
execFileSync('pwsh.exe', ['-NoProfile','-NonInteractive','-File',
  fileURLToPath(new URL('../rustdesk/Confirm-HostRelease.ps1',import.meta.url))],{stdio:'inherit'});
const read = name => readFileSync(join(resolve(folder),name),'utf8');
const receipt = {manifest:read('release-artifact-manifest.json'),signature:read('release-artifact-manifest.json.ed25519').trim()};
const promotion = JSON.parse(readFileSync(promotionFile,'utf8'));
assert.equal(promotion.guarded,true);
assert(Number.isFinite(Date.parse(promotion.promotedAt)));
const version = promotion.version;
const m = requireSignedWindows(version,receipt,folder);
execFileSync('git',['merge-base','--is-ancestor',m.sourceCommit,'HEAD']);
const pin = new URL('../../../.github/cloudcom-baseline.json',import.meta.url);
const baseline = JSON.parse(readFileSync(pin,'utf8'));
const old = baseline.binariesVersion.split('.').map(BigInt);
const next = version.split('.').map(BigInt);
const i = next.findIndex((n,j)=>n!==old[j]);
assert(i!==-1 && next[i]>old[i], 'Release must advance the signed Windows version');
assert(next[0]===BigInt(baseline.forkVersion.split('.')[0]) && next[1]===BigInt(baseline.forkVersion.split('.')[1]), 'Use the current server release line');
baseline.binariesVersion = version;
writeFileSync(new URL('./windows-release.json',import.meta.url),JSON.stringify(receipt,null,2)+'\n');
releaseVersions(baseline);
writeFileSync(pin,JSON.stringify(baseline,null,2)+'\n');
console.log('Review and commit both the signed Windows inventory and baseline pin.');
