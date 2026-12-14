import { guardBaseline } from '../verify-release.mjs';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createHash, randomUUID } from 'node:crypto';
import { existsSync, readFileSync, realpathSync, unlinkSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { strict as assert } from 'node:assert';

const cwd = fileURLToPath(new URL('../../../../', import.meta.url));
const repository = 'osvendor/cloudcom';
const run = (tool, ...args) => execFileSync(tool, args, { cwd, encoding: 'utf8' }).trim();
const git = (...args) => run('git', ...args);

export function validateVersion(version, previous) {
  const parse = value => {
    assert.equal(typeof value, 'string');
    assert(/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(value), 'Expected canonical MSI version');
    const [major, minor, patch] = value.split('.').map(Number);
    assert(major <= 255 && minor <= 255 && patch <= 65535, 'Version exceeds Windows Installer limits');
    return major * 16777216 + minor * 65536 + patch;
  };
  assert(parse(version) > Math.max(parse(previous), parse('0.131.6')), 'Cannot replace a shipped version');
}

// Both the build and the package step check the same protected main revision.
// A trusted workstation may already have a local GitHub CLI bridge.
export function readRepository(route) {
  const bridge = process.env.CLOUDCOM_GH_BRIDGE;
  const args = ['api', '--hostname', 'github.com', 'repos/' + repository + route];
  return JSON.parse(bridge ? run(process.execPath, realpathSync(bridge), ...args) : run('gh', ...args));
}

// GitHub CLI credentials remain with gh, never in the release manifest.
export function verifySource(commit, version, archive, create = false) {
  assert(/^[a-f0-9]{40}$/.test(commit), 'Full Git commit required');
  assert.equal(git('rev-parse', 'HEAD'), commit, 'Checkout differs from release commit');
  assert.equal(git('status', '--porcelain', '--untracked-files=normal'), '', 'Use a clean checkout');
  const baseline = JSON.parse(git('show', commit + ':.github/cloudcom-baseline.json'));
  guardBaseline(baseline);
  validateVersion(version, baseline.binariesVersion);
  assert.equal(version.split('.').slice(0, 2).join('.'), baseline.forkVersion.split('.').slice(0, 2).join('.'),
    'Use the same major and minor version as the server');
  assert.equal(baseline.repository, 'LanternOps/breeze');
  assert(/^v\d+\.\d+\.\d+$/.test(baseline.tag) && /^[a-f0-9]{40}$/.test(baseline.commit));
  git('merge-base', '--is-ancestor', baseline.commit, commit);
  const api = readRepository;
  assert.equal(api('/git/ref/heads/main').object.sha, commit, 'Release must use current main');
  const runs = api('/actions/workflows/cloudcom-ci.yml/runs?event=push&branch=main&head_sha=' + commit);
  const ci = runs.workflow_runs.find(r => r.head_sha === commit && r.event === 'push' &&
    r.head_branch === 'main' && r.repository.full_name === repository && r.conclusion === 'success');
  assert(ci, 'Successful CloudCom CI push run required for this commit');
  const filename = create ? archive : join(dirname(archive), randomUUID() + '.zip');
  assert(!existsSync(filename), 'Archive path already exists');
  git('archive', '--format=zip', '--output=' + filename, commit);
  try {
    const digest = createHash('sha256').update(readFileSync(filename)).digest('hex');
    return { digest, upstreamTag: baseline.tag, ciRunId: ci.id };
  } finally {
    if (!create) unlinkSync(filename);
  }
}
if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  const [command, commit, version, archive] = process.argv.slice(2);
  assert.equal(command, 'export');
  console.log(JSON.stringify(verifySource(commit, version, archive, true)));
}
