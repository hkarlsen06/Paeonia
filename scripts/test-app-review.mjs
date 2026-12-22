import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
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
  for (const name of ['scripts/app-store.mjs', 'scripts/asc.mjs', 'scripts/lib/app-review.mjs',
    'scripts/lib/app-store-connect.mjs', 'ios/app-store/config.json', 'ios/app-store/review-notes.txt']) {
    cpSync(join(root, name), file(name));
  }
  writeFileSync(file('ios/Version.xcconfig'), 'MARKETING_VERSION = ' + version + '\n');
  for (const name of ['ssh', 'asc']) cpSync(join(root, 'scripts/fixtures/review-transport.mjs'), file(name));
  const env = { PATH: dir + ':' + process.env.PATH, ASC_BIN: file('asc') };
  const options = { cwd: dir, env, encoding: 'utf8', timeout: 10000 };
  const build = '20261216.0025';
  const access = { inbox: 'primary@example.org', password: 'only-on-stdin', purchase: 'buyer@example.org',
    webmail: 'https://mail.example.org', reviewer: 'd6e799ac-8702-4a27-8643-97d462eb357c', partner: 'review1' };
  save('access.json', access);
  const video = Buffer.from('the recording');
  writeFileSync(file('review.mp4'), video);
  const review = {
    video: { version: '1.0.0', size: video.length, md5: createHash('md5').update(video).digest('hex'),
      chapters: { '00:05': 'Video call' } },
    versions: { [version]: { new: ['A new card'], sinceVideo: '' } },
  };
  save('ios/app-store/review.json', review);
  const remote = { version, build, reviewer: access.reviewer, releaseType: 'MANUAL', state: 'PREPARE_FOR_SUBMISSION',
    probes: 0, files: [], drafts: [], writes: 0 };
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
  return { run, remote, access, save, review, options };
}

const submit = ['--apply', '--submit'];

test('plan, create, rotate and submit use one attachment and keep secrets off the command line', t => {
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
  assert.equal(fields.contactEmail, 'contact@example.org');
  assert.equal(applied.files.length, 1);
  save('access.json', { ...access, password: 'rotated' });
  const rotated = run(applied, ['--apply']);
  assert.equal(rotated.detail.attributes.demoAccountPassword, 'rotated');
  assert.equal(rotated.files.length, 1);
  const sent = run(rotated, submit);
  assert.deepEqual(sent.submitted, { id: 'new-draft', platform: 'IOS', items: ['version-id'] });
  assert.equal(sent.writes, rotated.writes + 3);
  assert.equal(sent.probes, rotated.probes + 2);
});

test('the notes say which version the video shows and what changed since', t => {
  const { run, remote, save, review } = setup(t);
  const notes = () => run(remote, ['--apply']).detail.attributes.notes;
  assert.match(notes(), /New in 1\.0\.1\n- A new card\n[^]*Recorded with 1\.0\.0\. Nothing it shows has changed since\.\n00:05  Video call/);
  save('ios/app-store/review.json', { ...review, versions: { '1.0.1': { new: ['A new card'], sinceVideo: 'The button moved.' } } });
  assert.match(notes(), /Recorded with 1\.0\.0\. The button moved\.\n/);
  save('ios/app-store/review.json', { ...review, video: { ...review.video, version: '1.0.1' } });
  assert.match(notes(), /Recorded with 1\.0\.1\.\n/);
});

test('wrong versions, builds, access, notes or video fail before any write', t => {
  const { run, remote, access, save, review } = setup(t);
  for (const [changes, error] of [
    [{ state: 'PENDING_DEVELOPER_RELEASE' }, /editable/], [{ processing: 'PROCESSING' }, /valid, unexpired build/],
    [{ releaseType: 'AFTER_APPROVAL' }, /manual release/], [{ failProbe: 1 }, /Alex/],
  ]) assert.equal(run({ ...remote, ...changes }, submit, error).writes, 0);
  save('access.json', { ...access, partner: 'partner; echo' });
  assert.equal(run(remote, submit, /partner name/).writes, 0);
  save('access.json', access);
  // The previous version's entry must not stand in for a missing one.
  save('ios/app-store/review.json', { ...review, versions: { '1.0.0': review.versions['1.0.1'] } });
  assert.equal(run(remote, submit, /Add 1\.0\.1/).writes, 0);
  save('ios/app-store/review.json', { ...review, video: { ...review.video, md5: '0'.repeat(32) } });
  assert.equal(run(remote, submit, /not the recording/).writes, 0);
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

test('submission sends only this version and leaves other drafts alone', t => {
  const { run, remote } = setup(t);
  const message = { id: 'message-draft', platform: null, items: ['retention-message'] };
  const sent = run({ ...remote, drafts: [message] }, submit);
  assert.deepEqual(sent.submitted.items, ['version-id']);
  assert.deepEqual(sent.drafts[0], message);
  // A rerun after a failed submit finishes the draft it left.
  const left = { id: 'left-draft', platform: 'IOS', items: ['version-id'] };
  assert.equal(run({ ...remote, drafts: [message, left] }, submit).submitted.id, 'left-draft');
  run({ ...remote, drafts: [{ ...left, items: ['app-event'] }] }, submit, /exactly this version/);
  run({ ...remote, drafts: [left, { ...left, id: 'other-draft' }] }, submit, /more than one/);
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
    assert.match(result.stderr, /app-store review --apply/);
  }
});
