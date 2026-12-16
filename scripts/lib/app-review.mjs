import { execFileSync } from 'node:child_process';
import { constants, existsSync } from 'node:fs';
import { copyFile, lstat, mkdtemp, open, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { assertEditable, config, withAsc } from './app-store-connect.mjs';
import { Refused, reviewPacket } from '../review-packet.mjs';

function check(ok, message) {
  if (!ok) throw new Refused(message);
}

function text(value) {
  return typeof value === 'string' && value.trim() !== '' && !/[\p{Cc}]/u.test(value);
}

function email(value) {
  return text(value) && /^[^\s@<>]+@[^\s@<>]+\.[^\s@<>]+$/.test(value);
}

async function readAccess(directory) {
  for (let dir = directory; dir !== dirname(dir); dir = dirname(dir)) {
    check(!existsSync(join(dir, '.git')), 'Keep the private review directory outside Git checkouts.');
  }
  const file = await open(join(directory, 'access.json'), constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  let access;
  try {
    const info = await file.stat();
    check(info.isFile() && info.size < 16384 && info.nlink === 1 && info.uid === process.getuid() && !(info.mode & 0o077),
      'Use a private access.json owned by you with mode 0600.');
    access = JSON.parse(await file.readFile('utf8'));
  } finally {
    await file.close();
  }
  const { inbox, purchase, password, webmail, partner, reviewer } = access;
  check(email(inbox) && email(purchase) && inbox.toLowerCase() !== purchase.toLowerCase()
    && text(password) && [...password].length <= 100, 'Check both sign-in addresses and the inbox password in access.json.');
  const url = text(webmail) && URL.canParse(webmail) && new URL(webmail);
  check(url && url.protocol === 'https:' && !url.username && !url.password && !url.search && !url.hash,
    'Use the HTTPS webmail sign-in page without credentials, query or fragment.');
  check(text(partner) && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,47}$/.test(partner)
    && text(reviewer) && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(reviewer),
    'Supply the review partner name and the reviewer Paeonia UUID.');
  return access;
}

function checkPartner({ partner, reviewer }) {
  // The remote shell sees only the validated container name. Never send the login or invitation.
  let reply;
  try {
    reply = execFileSync('ssh', ['-T', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', 'depressed-louis',
      'sudo', '-n', 'docker', 'exec', '-i', 'paeonia-review-' + partner, '/app/serve', 'ready'], {
      input: reviewer + '\n', encoding: 'utf8', stdio: 'pipe', timeout: 30000, maxBuffer: 4096,
    });
  } catch { /* Treat any transport failure as unavailable. */ }
  check(reply?.trim() === 'invitation-ready',
    'Alex did not confirm a live invitation for this reviewer. Check the partner on depressed-louis.');
}

function included(response, version, relation, type) {
  const link = version.relationships?.[relation]?.data;
  if (link === null) return null;
  const item = response.included?.find(resource => resource.type === type && resource.id === link?.id);
  check(link?.type === type && item?.id && item.attributes, 'ASC did not return the requested build or review relationship.');
  return item;
}

async function readTarget(asc, packet) {
  const response = await asc(['api', 'GET', '/v1/apps/' + config.appId + '/appStoreVersions',
    '--query', 'filter[platform]=IOS', '--query', 'filter[versionString]=' + packet.version,
    '--query', 'include=build,appStoreReviewDetail']);
  const version = response?.data?.[0];
  check(response?.data?.length === 1 && !response.links?.next && version?.type === 'appStoreVersions' && version.id
    && version.attributes?.platform === 'IOS' && version.attributes.versionString === packet.version,
    'Expected one matching Paeonia iOS version in ASC.');
  try { assertEditable(version); } catch { throw new Refused('The App Store version is not editable.'); }
  check(version.attributes.releaseType === 'MANUAL', 'Select manual release in App Store Connect first.');
  const build = included(response, version, 'build', 'builds');
  check(build?.attributes.version === packet.build && build.attributes.processingState === 'VALID'
    && build.attributes.expired === false, 'Attach the exact valid, unexpired candidate build to the version first.');
  const detail = included(response, version, 'appStoreReviewDetail', 'appStoreReviewDetails');
  return { versionID: version.id, buildID: build.id, detail };
}

function reviewFields(packet, access, detail) {
  const values = {
    demoAccountRequired: true, demoAccountName: access.inbox, demoAccountPassword: access.password,
    notes: packet.notes + access.footer,
  };
  if (!detail) {
    const { firstName, lastName, email: address, phone } = access.contact ?? {};
    check(text(firstName) && text(lastName) && email(address) && text(phone) && /^\+[\d ()-]+$/.test(phone),
      'New review information needs contact.firstName, lastName, email and phone in access.json.');
    Object.assign(values, { contactFirstName: firstName, contactLastName: lastName, contactEmail: address, contactPhone: phone });
  }
  return values;
}

function matches(detail, fields) {
  return Object.entries(fields).every(([key, value]) => detail?.attributes[key] === value);
}

async function writeDetail(asc, target, fields) {
  const type = 'appStoreReviewDetails';
  const id = target.detail?.id;
  const data = { type, attributes: fields };
  if (id) data.id = id;
  else data.relationships = { appStoreVersion: { data: { type: 'appStoreVersions', id: target.versionID } } };
  const path = '/v1/' + type + (id ? '/' + id : '');
  const response = await asc(['api', id ? 'PATCH' : 'POST', path, '--body-file', '-', '--confirm'], { data });
  check(response?.data?.type === type && response.data.id && (!id || id === response.data.id),
    'Check the review detail in ASC before retrying.');
  return response.data.id;
}

async function attachment(asc, detailID, packet) {
  if (!detailID) return 'missing';
  const result = await asc(['api', 'GET', '/v1/appStoreReviewDetails/' + detailID + '/appStoreReviewAttachments', '--paginate']);
  check(Array.isArray(result?.data) && !result.links?.next, 'Could not check the review attachments.');
  if (result.data.length === 0) return 'missing';
  const [item] = result.data;
  const file = item.attributes;
  check(result.data.length === 1 && item.type === 'appStoreReviewAttachments'
    && file?.fileSize === packet.size && file.sourceFileChecksum?.toLowerCase() === packet.checksum,
    'Review attachments differ from the rehearsed video. Inspect them in ASC before retrying. Nothing was removed.');
  const state = file.assetDeliveryState?.state;
  check(state === 'COMPLETE' || state === 'UPLOAD_COMPLETE', 'Review video processing failed or is incomplete. Check ASC.');
  return state === 'COMPLETE' ? 'verified' : 'processing';
}

async function verifyAttachment(asc, detailID, packet) {
  // An upload receipt can precede both the list entry and final processing.
  for (const seconds of [0, 2, 4, 8, 16, 30, 30]) {
    if (seconds) await delay(seconds * 1000);
    if (await attachment(asc, detailID, packet) === 'verified') return;
  }
  throw new Refused('Apple has not finished processing the review video. Check ASC and rerun the plan.');
}

async function syncReview(asc, packet, access, { apply, submit }) {
  const target = await readTarget(asc, packet);
  let detailID = target.detail?.id;
  const fields = reviewFields(packet, access, target.detail);
  const change = !matches(target.detail, fields);
  const video = await attachment(asc, detailID, packet);
  checkPartner(access);
  console.log(JSON.stringify({ version: packet.version, build: packet.build, alex: 'invitation-ready',
    reviewDetails: change ? (detailID ? 'update' : 'create') : 'verified', video, apply, submit }));
  if (!apply) return;

  if (change) detailID = await writeDetail(asc, target, fields);
  if (video === 'missing') {
    await asc(['review', 'attachments-upload', '--review-detail', detailID, '--file', packet.video]);
  }
  await verifyAttachment(asc, detailID, packet);
  const saved = await readTarget(asc, packet);
  check(saved.versionID === target.versionID && saved.buildID === target.buildID && saved.detail?.id === detailID
    && matches(saved.detail, fields), 'ASC readback did not match the candidate, notes or credentials. Check App Review Information.');
  console.log('Verified the build, review notes, credentials and video in ASC.');
  if (!submit) return;
  checkPartner(access);
  await asc(['review', 'submit', '--app', config.appId, '--version-id', saved.versionID, '--build-id', saved.buildID, '--confirm']);
  console.log('Submitted the verified build for review with manual release.');
}

export async function appReview(directory, flags) {
  let temporary;
  let failure = 'Check the private directory, access.json, distribution record, review.json, review.mp4 and ffprobe.';
  try {
    directory = await realpath(directory);
    const access = await readAccess(directory);
    access.footer = '\nInbox  ' + access.webmail + '\nPurchase address  ' + access.purchase;
    const source = join(directory, 'review.mp4');
    check((await lstat(source)).isFile(), 'Use a local review.mp4 file.');
    // Probe, hash and upload a single private snapshot, even if the editor replaces the original.
    temporary = await mkdtemp(join(tmpdir(), 'paeonia-review-'));
    const video = join(temporary, 'review.mp4');
    await copyFile(source, video, constants.COPYFILE_FICLONE);
    const packet = await reviewPacket(directory, { video, privateDetailsBytes: Buffer.byteLength(access.footer) });
    check(packet.version !== config.heldReviewVersion, 'The held version’s review information must stay untouched.');
    failure = 'Private ASC operation failed. Check the version, App Review Information, attachments and submission status before retrying.';
    await withAsc(asc => syncReview(asc, packet, access, flags), { readOnly: !flags.apply, sensitive: true });
  } catch (error) {
    throw new Error(error instanceof Refused ? error.message : failure);
  } finally {
    if (temporary) await rm(temporary, { recursive: true, force: true });
  }
}
