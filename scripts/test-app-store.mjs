import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { copyFile, mkdir, mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { assertEditable, pngDimensions, root, withAsc } from './lib/app-store-connect.mjs';
import { seedVersionMetadata } from '../ios/Scripts/appstore-metadata-files.mjs';

const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMIUDAAAAFkAKGRCa6OAAAAAElFTkSuQmCC', 'base64');

test('the upload parser accepts finished artwork and rejects truncated files', () => {
  assert.deepEqual(pngDimensions(png, 'artwork'), [1, 1]);
  for (const length of [0, 20, 33, png.length - 1]) {
    assert.throws(() => pngDimensions(png.subarray(0, length), 'truncated'), /invalid|incomplete|truncated/);
  }
});

test('alpha channels and RGB transparency are rejected before uploading', () => {
  const alpha = Buffer.from(png);
  alpha[25] = 6;
  assert.throws(() => pngDimensions(alpha, 'alpha'), /opaque RGB/);
  const transparent = Buffer.alloc(18);
  transparent.writeUInt32BE(6);
  transparent.write('tRNS', 4, 'ascii');
  assert.throws(() => pngDimensions(Buffer.concat([png.subarray(0, 33), transparent, png.subarray(33)]), 'transparent'), /transparency/);
});

test('applying changes rejects released or reviewing versions', () => {
  for (const state of ['READY_FOR_DISTRIBUTION', 'WAITING_FOR_REVIEW', 'IN_REVIEW', 'PENDING_DEVELOPER_RELEASE', undefined]) {
    assert.throws(() => assertEditable({ attributes: { versionString: '1.0.0', appVersionState: state } }), /editable version/);
  }
  assert.throws(() => assertEditable({ attributes: { versionString: '1.0.0', appStoreState: 'READY_FOR_SALE' } }), /editable version/);
  assert.doesNotThrow(() => assertEditable({ attributes: { versionString: '1.0.1', appVersionState: 'PREPARE_FOR_SUBMISSION' } }));
});

test('credentials get a private temporary copy and read-only calls keep their write barrier after failure', async () => {
  const temporary = await mkdtemp(path.join(os.tmpdir(), 'paeonia-asc-test-'));
  const file = path.join(temporary, 'test-key.p8');
  await writeFile(file, 'test key', { mode: 0o644 });
  const before = process.env.ASC_PRIVATE_KEY_PATH;
  process.env.ASC_PRIVATE_KEY_PATH = file;
  let copy;
  try {
    await assert.rejects(withAsc(async (_asc, env) => {
      copy = env.ASC_PRIVATE_KEY_PATH;
      assert.notEqual(copy, file);
      assert.equal((await stat(copy)).mode & 0o777, 0o600);
      assert.equal(await readFile(copy, 'utf8'), 'test key');
      assert.equal(env.ASC_READ_ONLY, '1');
      throw new Error('interrupted');
    }), /interrupted/);
    await assert.rejects(stat(copy), { code: 'ENOENT' });
    assert.equal(await readFile(file, 'utf8'), 'test key');
  } finally {
    if (before === undefined) delete process.env.ASC_PRIVATE_KEY_PATH;
    else process.env.ASC_PRIVATE_KEY_PATH = before;
    await rm(temporary, { recursive: true, force: true });
  }
});

test('web commands keep the keychain that holds the Apple web session', async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'paeonia-asc-web-'));
  try {
    for (const name of ['scripts/asc.mjs', 'scripts/lib/app-store-connect.mjs', 'ios/app-store/config.json']) {
      await mkdir(path.dirname(path.join(dir, name)), { recursive: true });
      await copyFile(path.join(root, name), path.join(dir, name));
    }
    await writeFile(path.join(dir, 'ios/app-store/test-key.p8'), 'test key');
    await writeFile(path.join(dir, 'ios/app-store/.env'), 'ASC_PRIVATE_KEY_PATH=test-key.p8\n');
    const { cliVersion } = JSON.parse(await readFile(path.join(root, 'ios/app-store/config.json'), 'utf8'));
    const fake = path.join(dir, 'asc');
    await writeFile(fake, `#!/bin/sh\n[ "$1" = version ] && { echo ${cliVersion}; exit 0; }\n`
      + 'echo "bypass=${ASC_BYPASS_KEYCHAIN:-unset} key=${ASC_PRIVATE_KEY_PATH:-unset}"\n', { mode: 0o755 });
    const env = { ...process.env, ASC_BIN: fake };
    for (const name of ['ASC_BYPASS_KEYCHAIN', 'ASC_PRIVATE_KEY_PATH', 'ASC_KEY_ID', 'ASC_ISSUER_ID']) delete env[name];
    const run = (...args) => execFileSync(process.execPath, ['scripts/asc.mjs', ...args], { cwd: dir, env, encoding: 'utf8' });
    assert.match(run('--read-only', 'apps', 'list'), /bypass=1 key=\/.+AuthKey\.p8/);
    assert.match(run('web', 'privacy', 'pull'), /bypass=unset key=unset/);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('a new release preserves reviewed translations and URLs without taking a future version or overwriting edits', async () => {
  const metadata = await mkdtemp(path.join(os.tmpdir(), 'paeonia-metadata-test-'));
  const previous = { description: 'Reviewed Norwegian description', promotionalText: 'Reviewed promotion',
    supportUrl: 'https://paeonia.no/help', marketingUrl: 'https://paeonia.no', whatsNew: 'Reviewed notes' };
  try {
    for (const version of ['3.1.9', '3.1.10', '4.0.0']) {
      await mkdir(path.join(metadata, 'version', version), { recursive: true });
      await writeFile(path.join(metadata, 'version', version, 'no.json'), JSON.stringify(version === '3.1.10' ? previous : { description: version }));
    }
    assert.equal(await seedVersionMetadata(metadata, '3.1.11'), '3.1.10');
    const generated = path.join(metadata, 'version/3.1.11/no.json');
    assert.deepEqual(JSON.parse(await readFile(generated, 'utf8')), previous);
    await writeFile(generated, JSON.stringify({ ...previous, whatsNew: 'New approved notes' }));
    assert.equal(await seedVersionMetadata(metadata, '3.1.11'), null);
    assert.equal(JSON.parse(await readFile(generated, 'utf8')).whatsNew, 'New approved notes');
  } finally {
    await rm(metadata, { recursive: true, force: true });
  }
});

