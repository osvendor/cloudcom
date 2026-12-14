import { verifySource } from './release-source.mjs';
import fs from 'node:fs';
import path from 'node:path';
import { createHash, createPrivateKey, createPublicKey, sign, verify } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// Prepared release operator tool. Never invoked by merely importing/checking syntax.
// Does not change production, DB signing keys, Authenticode, or promotion state.
const KEY_FINGERPRINT = '02b7342427c801bd209994f4a15ab410dd3d4d5dc49c72b3eec0898890c34d74';
const names = ['agent', 'backup', 'watchdog', 'user-helper'].map(c => `breeze-${c}-windows-amd64.exe`).concat('breeze-agent.msi').sort();
const manifestNames = ['release-artifact-manifest.json', 'release-artifact-manifest.json.ed25519'];
const assert = (ok, message) => { if (!ok) throw new Error(message); };
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
function regular(file) {
  const stat = fs.lstatSync(file);
  assert(stat.isFile() && !stat.isSymbolicLink(), `Expected regular file: ${file}`);
  return fs.readFileSync(file);
}
const args = process.argv.slice(2);
assert(args.shift() === '--execute', 'Prepared only. Requires --execute --dist PATH --output NEW_PATH --source-archive PATH --private-key PATH');
assert(args.length === 16, 'Eight named arguments required, including --source-commit, --source-sha256, --version and --upstream-tag');
const options = {};
for (let i = 0; i < args.length; i += 2) {
  assert(['--dist', '--output', '--source-archive', '--private-key', '--source-commit', '--source-sha256','--version','--upstream-tag'].includes(args[i]) && !Object.hasOwn(options, args[i]), 'Unknown or duplicate option');
  options[args[i]] = ['--source-commit', '--source-sha256','--version','--upstream-tag'].includes(args[i]) ? args[i + 1] : path.resolve(args[i + 1]);
}
const VERSION = options['--version'];
assert(/^\d+\.\d+\.\d+$/.test(VERSION) && /^v\d+\.\d+\.\d+$/.test(options['--upstream-tag']), 'Invalid release versions');
const SOURCE = options['--source-commit'], SOURCE_SHA = options['--source-sha256'];
assert(/^[0-9a-f]{40}$/.test(SOURCE) && /^[0-9a-f]{64}$/.test(SOURCE_SHA), 'Exact reviewed source commit/hash required');
const dist = options['--dist'], output = options['--output'];
assert(!fs.existsSync(output), 'Output must be a new reviewed directory');
assert(sha(regular(options['--source-archive'])) === SOURCE_SHA, 'Wrong exact source archive');
const proof = verifySource(SOURCE, VERSION, options['--source-archive']);
assert(proof.digest === SOURCE_SHA && proof.upstreamTag === options['--upstream-tag'], 'Git archive or upstream tag mismatch');
const buildBytes = regular(path.join(dist, 'build-manifest.json'));
const build = JSON.parse(buildBytes.toString('utf8').replace(/^\uFEFF/, ''));
assert(build.Version === VERSION && build.SourceCommit === SOURCE && build.SourceIncludesWorkingPatch === false, 'Build provenance mismatch');
assert(build.SourceArchiveSHA256 === SOURCE_SHA && build.UpstreamTag === options['--upstream-tag'] && build.Edition === 'SelfHost', 'Build source/edition mismatch');
assert(build.PlatformAuthenticodeSigned === true, 'Expected an Authenticode-signed build');
assert(Array.isArray(build.Assets) && build.Assets.length === 5 && JSON.stringify(build.Assets.map(a => a.Name).sort()) === JSON.stringify(names), 'Exactly five expected assets required');
const actualNames = fs.readdirSync(dist).filter(n => /\.(exe|msi)$/i.test(n)).sort();
assert(JSON.stringify(actualNames) === JSON.stringify(names), 'Unexpected native assets in build directory');
const assets = names.map(Name => {
  const bytes = regular(path.join(dist, Name));
  const entry = build.Assets.find(a => a.Name === Name);
  const Sha256 = sha(bytes), Size = bytes.length;
  assert(Size > 0 && entry.Size === Size && entry.Sha256 === Sha256, `Build asset changed: ${Name}`);
  return { Name, Size, Sha256, bytes };
});
// Recheck on the packaging host, and bind the verified files to the bytes in memory.
assert(process.platform === 'win32', 'Windows Authenticode verification required');
const verifyScript = fileURLToPath(new URL('./Confirm-ReleaseSignatures.ps1', import.meta.url));
const verified = JSON.parse(execFileSync('pwsh.exe',
  ['-NoProfile','-NonInteractive','-File',verifyScript,'-Dist',dist,'-Version',VERSION], {encoding:'utf8'}));
assert(assets.every(a => verified[a.Name] === a.Sha256), 'Signature-verified bytes differ from staged artifacts');
// Key material is read only during explicit execution; never logged or copied.
const privateKey = createPrivateKey(regular(options['--private-key']));
const publicKey = createPublicKey(privateKey);
assert(privateKey.asymmetricKeyType === 'ed25519' && sha(publicKey.export({format:'der', type:'spki'})) === KEY_FINGERPRINT, 'Unexpected artifact signing key');
const artifact = {
  schemaVersion: 1, repository: 'osvendor/cloudcom', release: `v${VERSION}`, sourceCommit: SOURCE,
  assets: assets.map(a => ({name:a.Name, size:a.Size, sha256:a.Sha256, edition:'self-host', platformTrust:'windows-authenticode-required'})),
  provenance: {ciRunId:proof.ciRunId, sourceArchiveSha256:SOURCE_SHA, buildManifestSha256:sha(buildBytes), platformAuthenticodeSigned:true},
};
const artifactBytes = Buffer.from(JSON.stringify(artifact, null, 2) + '\n');
const artifactSig = sign(null, artifactBytes, privateKey);
assert(verify(null, artifactBytes, publicKey, artifactSig), 'Installer manifest self-verification failed');
fs.mkdirSync(output, {mode:0o700});
const stage = path.join(output, 'fleet');
fs.mkdirSync(stage, {mode:0o700});
for (const a of assets) fs.writeFileSync(path.join(stage, a.Name), a.bytes, {flag:'wx'});
fs.writeFileSync(path.join(stage, manifestNames[0]), artifactBytes, {flag:'wx'});
// API installer verifier requires base64 text; outer openssl verifier requires raw64.
fs.writeFileSync(path.join(stage, manifestNames[1]), artifactSig.toString('base64') + '\n', {flag:'wx'});
const fleet = path.join(output, 'fleet.zip');
execFileSync('tar', ['-a', '-cf', fleet, '-C', stage, ...names, ...manifestNames], {stdio:'pipe'});
const members = execFileSync('tar', ['-tf', fleet], {encoding:'utf8'}).trim().split(/\r?\n/).sort();
assert(JSON.stringify(members) === JSON.stringify([...names, ...manifestNames].sort()), 'Fleet archive member mismatch');
const check = path.join(output, 'archive-verification');
fs.mkdirSync(check);
execFileSync('tar', ['-xf', fleet, '-C', check], {stdio:'pipe'});
const expected = Object.fromEntries(assets.map(a => [a.Name, a.Sha256]));
expected[manifestNames[0]] = sha(artifactBytes);
expected[manifestNames[1]] = sha(artifactSig.toString('base64') + '\n');
for (const name of members) assert(sha(regular(path.join(check,name))) === expected[name], `Archive content mismatch: ${name}`);
const release = {
  version:VERSION, sourceCommit:SOURCE, sourceArchiveSha256:SOURCE_SHA, edition:'SelfHost', automaticPromotion:false,
  assets:assets.map(({Name,Size,Sha256}) => ({Name,Size,Sha256})), archiveSha256:sha(regular(fleet)),
  installerManifestFiles:Object.fromEntries(manifestNames.map(n => [n,expected[n]])),
  buildManifestSha256:sha(buildBytes), artifactPublicKeyDerSha256:KEY_FINGERPRINT,
};
const releaseBytes = Buffer.from(JSON.stringify(release, null, 2) + '\n');
const releaseSig = sign(null, releaseBytes, privateKey);
assert(releaseSig.length === 64 && verify(null, releaseBytes, publicKey, releaseSig), 'Outer release signature failed');
fs.writeFileSync(path.join(output,'release.json'), releaseBytes, {flag:'wx'});
fs.writeFileSync(path.join(output,'release.sig'), releaseSig, {flag:'wx'});
fs.writeFileSync(path.join(output,'ed25519-public.pem'), publicKey.export({format:'pem',type:'spki'}), {flag:'wx'});
fs.writeFileSync(path.join(output,'build-manifest.json'), buildBytes, {flag:'wx'});
console.log(JSON.stringify({version:VERSION,sourceCommit:SOURCE,archiveSha256:release.archiveSha256,assets:5,promoted:false}));
