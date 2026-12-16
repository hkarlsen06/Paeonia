import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { root } from './lib/app-store-connect.mjs';

function setup(t, version = '1.0.1') {
  const dir = mkdtempSync(join(tmpdir(), 'paeonia-review-test-'));
  t.after(() => rmSync(dir, { force: true, recursive: true }));
  const file = name => join(dir, name);
  const save = (name, data) => writeFileSync(file(name), JSON.stringify(data), { mode: 0o600 });
  const read = name => JSON.parse(readFileSync(file(name), 'utf8'));
  // No developer credentials, production CLI or real SSH in this fixture.
  for (const name of ['scripts/app-store.mjs', 'scripts/asc.mjs', 'scripts/review-packet.mjs',
    'scripts/lib/app-review.mjs', 'scripts/lib/app-store-connect.mjs',
    'ios/app-store/config.json', 'ios/app-store/encrypted-review-notes.txt']) {
    cpSync(join(root, name), file(name));
  }
  for (const name of ['ssh', 'asc']) cpSync(join(root, 'scripts/fixtures/review-transport.mjs'), file(name));
  const env = { PATH: dir + ':' + process.env.PATH, ASC_BIN: file('asc') };
  const options = { cwd: dir, env, encoding: 'utf8', timeout: 10000 };
  const build = '20261216.0025';
  const access = { inbox: 'primary@example.org', password: 'only-on-stdin', purchase: 'buyer@example.org',
    webmail: 'https://mail.example.org', reviewer: 'd6e799ac-8702-4a27-8643-97d462eb357c', partner: 'review1',
    contact: { firstName: 'Taylor', lastName: 'Demo', phone: '+12025550123', email: 'contact@example.org' } };
  const record = { kind: 'private_distribution_candidate', signing: 'apple_distribution', version, build,
    source: { signature: 'git_verify_commit_passed', dirty: false }, toolchain: { platform: 'iphoneos' },
    evidence_sha256: ['a'.repeat(64)], components: [{ id: 'no.paeonia.app', tree_sha256: 'b'.repeat(64) }] };
  save('access.json', access);
  save('record.json', record);
  execFileSync('ffmpeg', ['-loglevel', 'error', '-f', 'lavfi', '-i', 'color=s=16x16:r=1:d=12', file('review.mp4')]);
  const packet = (...args) => execFileSync(process.execPath, ['scripts/review-packet.mjs', ...args], options);
  const report = JSON.parse(packet('--template'));
  Object.assign(report, { build, devices: [{ model: 'iPhone 16', os: '27.3' }], sameFeaturesAcrossRegions: true, servicesConfirmed: true });
  Object.keys(report.chapters).forEach((key, i) => { report.chapters[key] = '00:0' + i; });
  save('review.json', report);
  report.rehearsal = { ...Object.fromEntries(Object.keys(report.rehearsal).map(key => [key, true])),
    secondsToFirstSample: 44, packetSHA256: packet('--draft', dir).split('\n')[1].split(' ')[1] };
  save('review.json', report);
  const remote = { version, build, reviewer: access.reviewer, releaseType: 'MANUAL', state: 'PREPARE_FOR_SUBMISSION',
    probes: 0, files: [], writes: 0 };
  function run(state, flags, expectedError) {
    save('remote.json', state);
    const result = spawnSync(process.execPath, ['scripts/app-store.mjs', 'review', dir, ...flags], options);
    const output = result.stdout + result.stderr;
    for (const value of [access.inbox, access.password, access.purchase, access.webmail, access.reviewer]) {
      assert(!output.includes(value), 'private data in command output');
    }
    assert.equal(result.status, expectedError ? 1 : 0, output);
    if (expectedError) assert.match(result.stderr, expectedError);
    const saved = read('remote.json');
    if (!flags.includes('--submit') || expectedError) assert.equal(saved.submitted, undefined);
    return saved;
  }
  return { run, remote, access, save, report, record, options };
}

const submit = ['--apply', '--submit'];

test('plan, create, rotate and submit use one rehearsed attachment and keep secrets off the command line', t => {
  const { run, remote, access, save } = setup(t);
  const plan = run({ ...remote, plan: true }, []);
  assert.equal(plan.writes, 0);
  assert.equal(plan.probes, 1);
  const applied = run(remote, ['--apply']);
  const fields = applied.detail.attributes;
  assert.equal(fields.demoAccountRequired, true);
  assert.equal(fields.demoAccountName, access.inbox);
  assert.equal(fields.demoAccountPassword, access.password);
  assert(fields.notes.includes(access.purchase) && fields.notes.includes(access.webmail));
  assert(!fields.notes.includes(access.password) && !fields.notes.includes('{{'));
  assert.equal(applied.files.length, 1);
  save('access.json', { ...access, password: 'rotated' });
  const rotated = run(applied, ['--apply']);
  assert.equal(rotated.detail.attributes.demoAccountPassword, 'rotated');
  assert.equal(rotated.files.length, 1);
  const sent = run(rotated, submit);
  assert.deepEqual(sent.submitted, ['version-id', 'build-id']);
  assert.equal(sent.writes, rotated.writes + 1);
  assert.equal(sent.probes, rotated.probes + 2);
});

test('the held version is protected even with a later build and a complete rehearsal', t => {
  const { run, remote } = setup(t, '1.0.0');
  assert.equal(run(remote, submit, /held version/).writes, 0);
});

test('wrong versions, builds, access or rehearsal evidence fail before any write', t => {
  const { run, remote, access, save, record, report } = setup(t);
  for (const [changes, error] of [
    [{ state: 'PENDING_DEVELOPER_RELEASE' }, /editable/], [{ build: '20261207.2259' }, /candidate build/],
    [{ releaseType: 'AFTER_APPROVAL' }, /manual release/], [{ failProbe: 1 }, /Alex/],
  ]) assert.equal(run({ ...remote, ...changes }, submit, error).writes, 0);
  save('access.json', { ...access, partner: 'partner; echo' });
  assert.equal(run(remote, submit, /partner name/).writes, 0);
  save('access.json', access);
  save('record.json', { ...record, build: '20261207.2259' });
  assert.equal(run(remote, submit, /later build/).writes, 0);
  save('record.json', record);
  save('review.json', { ...report, chapters: { ...report.chapters, deletion: '00:10' } });
  assert.equal(run(remote, submit, /Rehearse/).writes, 0);
});

test('readback, terminal upload failures and loss of Alex after upload prevent submission', t => {
  const { run, remote } = setup(t);
  run({ ...remote, failWrite: true }, submit, /ASC/);
  run({ ...remote, masked: true }, submit, /readback/);
  run({ ...remote, uploadState: 'FAILED' }, submit, /processing/);
  const partial = run({ ...remote, failProbe: 2 }, submit, /Alex/);
  assert.equal(partial.files.length, 1);
  partial.files[0].attributes.sourceFileChecksum = '0'.repeat(32);
  assert.equal(run(partial, submit, /attachments differ/).writes, partial.writes);
});

test('submission needs explicit approval and routes agents away from direct CLI writes', t => {
  const { run, remote, options } = setup(t);
  run(remote, ['--submit'], /requires review/);
  run(remote, [...submit, '--dry-run'], /Choose/);
  for (const args of [['review', 'submit'], ['review', 'submissions-submit'], ['publish', 'appstore', '--submit'],
    ['review', '--profile', 'test', 'submit'], ['review', 'submissions-update', '--submitted=true'],
    ['review', 'submissions-update', '--submitted'], ['review', 'submit', '--dry-run', '--dry-run=false'],
    ['api', 'PATCH', '/v1/reviewSubmissions/22']]) {
    const result = spawnSync(process.execPath, ['scripts/asc.mjs', ...args, '--confirm'], options);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /app-store review DIRECTORY/);
  }
});
