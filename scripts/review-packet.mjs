#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';

const chapters = {
  launch: 'Launch and sign-in',
  purchase: 'Subscription',
  pairing: 'Private invitation and encryption',
  sharing: 'Question, widget, chat, game and memory',
  restore: 'Streak restore',
  location: 'Location permissions',
  call: 'Video call',
  screen: 'Screen sharing',
  safety: 'Reporting and blocking',
  deletion: 'Account deletion',
};

const checks = ['independentCleanInstall', 'oneLoginWithoutHelp', 'paidFeaturesAndSamples',
  'expiredAccountPurchase', 'checkedVideoAndTimestamps', 'freshReviewerAccess', 'expiredSandboxSubscription',
  'bothCodesInOneInbox', 'buyerReachedPaywallWithoutInvite'];

const form = {
  build: '', devices: [{ model: '', os: '' }], sameFeaturesAcrossRegions: false, servicesConfirmed: false,
  chapters: Object.fromEntries(Object.keys(chapters).map(name => [name, ''])),
  rehearsal: { packetSHA256: '', secondsToFirstSample: null, ...Object.fromEntries(checks.map(name => [name, false])) },
  privateDetailsBytes: null,
};

export class Refused extends Error {}

function require(condition, reason) {
  if (!condition) throw new Refused(reason);
}

function device({ model, os }) {
  require(typeof model === 'string' && /^(iPhone|iPad) [A-Za-z0-9 .()-]{1,40}$/.test(model)
    && typeof os === 'string' && /^\d{1,2}\.\d{1,2}(\.\d{1,2})?$/.test(os), 'Enter a device model and numeric OS version.');
  return `${model} on ${model.startsWith('iPad') ? 'iPadOS' : 'iOS'} ${os}`;
}

function videoIndex(file, times) {
  const probe = execFileSync('ffprobe', [
    '-v', 'error', '-protocol_whitelist', 'file', '-f', 'mov', '-select_streams', 'V:0',
    '-show_entries', 'stream=duration', '-of', 'json', file,
  ], { stdio: ['ignore', 'pipe', 'pipe'], timeout: 15000 });
  const duration = Number(JSON.parse(probe).streams[0]?.duration);
  require(Number.isFinite(duration) && duration > 0, 'Check the video track in review.mp4.');
  let previous = -1;
  return Object.fromEntries(Object.entries(chapters).map(([name, title]) => {
    const time = times?.[name];
    require(typeof time === 'string' && /^\d\d:[0-5]\d$/.test(time), `Enter MM:SS for ${name}.`);
    const [minutes, seconds] = time.split(':').map(Number);
    const start = minutes * 60 + seconds;
    require((previous === -1 ? start === 0 : previous < start) && start < duration,
      `Check the start time for ${name}. Start at 00:00 and keep chapters in order and inside the video.`);
    previous = start;
    return [name, `${time}  ${title}`];
  }));
}

export async function reviewPacket(directory, { draft = false, video = resolve(directory, 'review.mp4'), privateDetailsBytes } = {}) {
  const read = async file => JSON.parse(await readFile(resolve(directory, file), 'utf8'));
  const record = await read('record.json');
  const report = await read('review.json');
  const { build, version } = record;
  const app = record.components?.find(item => item.id === 'no.paeonia.app');
  require(record.kind === 'private_distribution_candidate' && record.signing === 'apple_distribution'
    && record.source?.signature === 'git_verify_commit_passed' && record.source.dirty === false
    && record.toolchain?.platform === 'iphoneos' && Array.isArray(record.evidence_sha256) && record.evidence_sha256.length
    && typeof app?.tree_sha256 === 'string' && /^[a-f0-9]{64}$/.test(app.tree_sha256)
    && typeof version === 'string' && /^\d+(?:\.\d+){1,2}$/.test(version)
    && typeof build === 'string' && /^\d{8}\.\d{4}$/.test(build)
    && build > '20261207.2259' && report.build === build, 'Use the matching distribution record for a later build.');
  require(Array.isArray(report.devices) && report.devices.length, 'List the devices tested.');
  const devices = report.devices.map(device).join(', ');
  require(report.sameFeaturesAcrossRegions === true && report.servicesConfirmed === true,
    'Verify the services and regional availability shown in the video.');
  const template = await readFile(new URL('../ios/app-store/encrypted-review-notes.txt', import.meta.url), 'utf8');
  require(template.includes('{{chapters}}'), 'Include {{chapters}} in the video section of the notes.');
  const index = videoIndex(video, report.chapters);
  const notes = template.replace('{{chapters}}', [index.restore, index.call, index.screen].join('\n'));
  require(!notes.includes('{{') && Buffer.byteLength(notes) <= 4000, 'Check the template fields and the 4,000-byte limit.');

  // Changing a device or an unlisted chapter also invalidates the rehearsal.
  const evidence = JSON.stringify([app.tree_sha256, version, build, devices, index, notes]);
  const hash = createHash('sha256').update(evidence).update('\0');
  // Apple reports the original attachment's MD5 in sourceFileChecksum.
  const attachment = createHash('md5');
  let size = 0;
  for await (const chunk of createReadStream(video)) {
    hash.update(chunk);
    attachment.update(chunk);
    size += chunk.length;
  }
  const digest = hash.digest('hex');
  if (draft) return { notes: `REHEARSAL ONLY\npacketSHA256 ${digest}\n\n${notes}` };

  const result = report.rehearsal;
  require(result?.packetSHA256 === digest, 'Rehearse this exact build, video and draft before continuing.');
  for (const name of checks) require(result[name] === true, `Complete the rehearsal check for ${name}.`);
  require(Number.isFinite(result.secondsToFirstSample) && result.secondsToFirstSample > 0 && result.secondsToFirstSample < 300,
    'Rehearse access to the first sample in under five minutes.');
  const extraBytes = privateDetailsBytes ?? report.privateDetailsBytes;
  require(Number.isSafeInteger(extraBytes) && extraBytes > 0 && Buffer.byteLength(notes) + extraBytes <= 4000,
    'Count the private inbox details and keep the entire note within 4,000 bytes.');
  return { notes, version, build, video, size, checksum: attachment.digest('hex') };
}

async function main() {
  const args = process.argv.slice(2);
  if (args.length === 1 && args[0] === '--template') {
    console.log(JSON.stringify(form, null, 2));
  } else {
    const draft = args[0] === '--draft';
    if (draft) args.shift();
    require(args.length === 1 && !args[0].startsWith('-'),
      'Run node scripts/review-packet.mjs --template or node scripts/review-packet.mjs [--draft] DIRECTORY.');
    process.stdout.write((await reviewPacket(args[0], { draft })).notes);
  }
}

if (import.meta.main) main().catch(error => {
  console.error(error instanceof Refused ? error.message : 'Check record.json, review.json, review.mp4 and ffprobe.');
  process.exitCode = 1;
});
