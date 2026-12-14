import { test } from 'node:test';
import assert from 'node:assert/strict';
import { validateVersion, verifySource } from './release-source.mjs';

test('native releases advance beyond both the signed floor and the promoted version', () => {
  validateVersion('0.131.7', '0.131.6');
  validateVersion('0.132.0', '0.131.65535');
  validateVersion('1.0.0', '0.255.65535');
  assert.throws(() => validateVersion('0.131.6', '0.130.4'), /shipped/);
  assert.throws(() => validateVersion('0.132.2', '0.132.2'), /shipped/);
  assert.throws(() => validateVersion('0.132.2', '0.132.10'), /shipped/);
});

test('reject noncanonical and unrepresentable MSI versions', () => {
  for (const version of ['00.132.0', '1.2', '1.2.3-dev', 'v1.2.3', '256.0.0', '1.256.0', '1.2.65536', '1.2.3.4']) {
    assert.throws(() => validateVersion(version, '0.131.6'));
  }
  assert.throws(() => validateVersion('1.0.0', undefined));
});

test('never accept mutable refs or abbreviated hashes for a signing build', () => {
  for (const ref of ['main', 'v1.2.3', 'ab89100']) {
    assert.throws(() => verifySource(ref, '1.2.3', 'unused'), /Full Git commit/);
  }
});
