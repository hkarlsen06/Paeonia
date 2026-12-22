#!/usr/bin/env node
// Substitute both external processes. The test owns this directory and all its inputs.
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';

const args = process.argv.slice(2);
const [command, operation, path] = args;
const flag = name => args[args.indexOf(name) + 1];
const state = JSON.parse(readFileSync('remote.json', 'utf8'));
const login = JSON.parse(readFileSync('access.json', 'utf8'));
const stdin = () => readFileSync(0, 'utf8');
const print = data => console.log(JSON.stringify(data));
const build = { type: 'builds', id: 'build-id', attributes: { version: state.build, processingState: state.processing ?? 'VALID', expired: false } };
const version = { type: 'appStoreVersions', id: 'version-id', attributes: {
  versionString: state.version, platform: 'IOS', appVersionState: state.state, releaseType: state.releaseType,
}, relationships: { build: { data: build }, appStoreReviewDetail: { data: state.detail ?? null } } };
const sensitive = [login.inbox, login.purchase, login.password, login.webmail, login.reviewer];
assert(!sensitive.some(value => args.join(' ').includes(value)));
if (command === 'version') {
  console.log(JSON.parse(readFileSync('ios/app-store/config.json')).cliVersion);
  process.exit(0);
}
if (command === '-T') {
  assert.deepEqual(args.slice(-5), ['exec', '-i', 'paeonia-review-' + login.partner, '/app/serve', 'ready']);
  assert.equal(stdin().trim(), state.reviewer);
  console.log(++state.probes === state.failProbe ? 'offline' : 'invitation-ready');
} else if (command === 'api' && operation === 'GET') {
  if (state.plan) assert.equal(process.env.ASC_READ_ONLY, '1');
  if (path.endsWith('/appStoreVersions') && !args.some(arg => arg.startsWith('filter[versionString]'))) {
    print({ included: [{ type: 'appStoreReviewDetails', attributes: { contactFirstName: 'Taylor', contactLastName: 'Demo',
      contactEmail: 'contact@example.org', contactPhone: '+12025550123' } }] });
  } else if (path.endsWith('/appStoreVersions')) {
    assert(args.includes('filter[versionString]=' + state.version));
    print({ data: [version], included: state.detail ? [build, state.detail] : [build] });
  } else {
    assert.equal(path, '/v1/appStoreReviewDetails/review-id/appStoreReviewAttachments');
    print({ data: state.files });
  }
} else {
  assert.notEqual(process.env.ASC_READ_ONLY, '1');
  state.writes++;
  if (command === 'api') {
    const { data } = JSON.parse(stdin());
    assert.equal(flag('--body-file'), '-');
    assert(args.includes('--confirm'));
    if (state.detail) {
      assert.equal(operation, 'PATCH');
      assert.equal(path, '/v1/appStoreReviewDetails/review-id');
      Object.assign(state.detail.attributes, data.attributes);
    } else {
      assert.equal(operation, 'POST');
      assert.equal(data.relationships.appStoreVersion.data.id, version.id);
      state.detail = { ...data, id: 'review-id' };
    }
    if (state.failWrite) {
      console.error(JSON.stringify(data));
      console.log(JSON.stringify(data));
      process.exit(1);
    }
    if (state.masked) state.detail.attributes.demoAccountPassword = '***';
    print({ data: state.detail });
  } else if (command === 'review' && operation === 'attachments-upload') {
    assert.equal(flag('--review-detail'), state.detail.id);
    const file = readFileSync(flag('--file'));
    state.files.push({ type: 'appStoreReviewAttachments', attributes: {
      fileSize: file.length, sourceFileChecksum: createHash('md5').update(file).digest('hex'),
      assetDeliveryState: { state: state.uploadState ?? 'COMPLETE' },
    } });
    print({ data: state.files.at(-1) });
  } else {
    assert.deepEqual([command, operation], ['review', 'submit']);
    assert(args.includes('--confirm'));
    state.submitted = [flag('--version-id'), flag('--build-id')];
    print({ submitted: true });
  }
}
writeFileSync('remote.json', JSON.stringify(state));
