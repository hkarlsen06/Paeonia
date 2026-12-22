import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { constants, existsSync } from 'node:fs';
import { copyFile, lstat, mkdtemp, open, readFile, realpath, rm } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { assertEditable, config, releaseVersion, store, withAsc } from './app-store-connect.mjs';

// The recording and the logins. scripts/review-partner/setup writes access.json here.
const reviewDirectory = join(homedir(), '.local/share/paeonia-release/review');

class Refused extends Error {}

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

// One recording serves every version until a feature it shows works differently. The notes say which
// version it shows and what has changed since, so each version needs its own entry in review.json.
async function reviewPacket(video, footer) {
  const version = await releaseVersion();
  const { video: recorded, versions } = JSON.parse(await readFile(join(store, 'review.json'), 'utf8'));
  const entry = versions[version];
  check(Array.isArray(entry?.new) && entry.new.length && entry.new.every(text) && typeof entry.sinceVideo === 'string',
    `Add ${version} to ios/app-store/review.json: what is new, and what changed since the video ("" for nothing).`);
  const bytes = await readFile(video);
  // Apple reports the original attachment's MD5 in sourceFileChecksum.
  const checksum = createHash('md5').update(bytes).digest('hex');
  check(bytes.length === recorded.size && checksum === recorded.md5,
    'review.mp4 is not the recording in ios/app-store/review.json. Update its version, size, md5 and chapters together.');
  const change = entry.sinceVideo.trim() || 'Nothing it shows has changed since.';
  const fields = {
    version, new: entry.new.map(line => '- ' + line).join('\n'),
    video: [recorded.version === version ? `Recorded with ${version}.` : `Recorded with ${recorded.version}. ${change}`,
      ...Object.entries(recorded.chapters).map(([time, title]) => `${time}  ${title}`)].join('\n'),
  };
  const template = await readFile(join(store, 'review-notes.txt'), 'utf8');
  const notes = template.replace(/{{(\w+)}}/g, (_, name) => fields[name]) + footer;
  check(Buffer.byteLength(notes) <= 4000, 'Shorten the review notes to 4,000 bytes.');
  return { version, video, size: bytes.length, checksum, notes };
}

function checkPartner({ partner, reviewer }) {
  // The remote shell sees only the validated container name. Never send the login or invitation.
  let reply;
  try {
    reply = execFileSync('ssh', ['-T', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', 'down-south',
      'sudo', '-n', 'docker', 'exec', '-i', 'paeonia-review-' + partner, '/app/serve', 'ready'], {
      input: reviewer + '\n', encoding: 'utf8', stdio: 'pipe', timeout: 30000, maxBuffer: 4096,
    });
  } catch { /* Treat any transport failure as unavailable. */ }
  check(reply?.trim() === 'invitation-ready',
    'Alex did not confirm a live invitation for this reviewer. Check the partner on down-south.');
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
  check(build?.attributes.processingState === 'VALID' && build.attributes.expired === false,
    'Attach a valid, unexpired build to the version first.');
  const detail = included(response, version, 'appStoreReviewDetail', 'appStoreReviewDetails');
  return { versionID: version.id, buildID: build.id, build: build.attributes.version, detail };
}

const contactFields = ['contactFirstName', 'contactLastName', 'contactEmail', 'contactPhone'];

// Apple usually copies the contact to a new version. Take it from an earlier one when it didn't.
async function earlierContact(asc) {
  const response = await asc(['api', 'GET', '/v1/apps/' + config.appId + '/appStoreVersions',
    '--query', 'filter[platform]=IOS', '--query', 'include=appStoreReviewDetail']);
  const contact = response?.included?.map(item => item.attributes)
    .find(attributes => contactFields.every(name => text(attributes?.[name])));
  check(contact, 'Fill in the App Review contact in App Store Connect first.');
  return Object.fromEntries(contactFields.map(name => [name, contact[name]]));
}

async function reviewFields(asc, packet, access, detail) {
  return {
    demoAccountRequired: true, demoAccountName: access.inbox, demoAccountPassword: access.password, notes: packet.notes,
    ...(detail ? {} : await earlierContact(asc)),
  };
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
    'Review attachments differ from review.mp4. Inspect them in ASC before retrying. Nothing was removed.');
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

// `asc review submit` fails while the app has another draft submission without a platform, such as a
// retention message. Those drafts are someone else's, so the version gets a submission of its own.
async function submitVersion(asc, versionID) {
  const response = await asc(['api', 'GET', '/v1/apps/' + config.appId + '/reviewSubmissions',
    '--query', 'filter[state]=READY_FOR_REVIEW']);
  check(Array.isArray(response?.data) && !response.links?.next, 'Could not check the draft submissions in ASC.');
  const drafts = response.data.filter(draft => draft.attributes?.platform === 'IOS');
  check(drafts.length < 2, 'ASC has more than one iOS draft submission. Nothing was submitted.');
  const id = drafts[0]?.id
    ?? (await asc(['review', 'submissions-create', '--app', config.appId, '--platform', 'IOS']))?.data?.id;
  check(id, 'ASC did not return the new submission. Check the submission status before retrying.');
  await asc(['review', 'items-add', '--submission', id, '--item-type', 'appStoreVersions', '--item-id', versionID,
    '--if-exists', 'skip']);
  // A draft left by someone else can hold more than the version, and submitting sends all of it.
  const items = await asc(['review', 'items-list', '--submission', id, '--include', 'appStoreVersion']);
  check(items?.data?.length === 1 && items.data[0].relationships?.appStoreVersion?.data?.id === versionID,
    'The iOS draft submission does not hold exactly this version. Inspect it in ASC. Nothing was submitted.');
  await asc(['review', 'submissions-submit', '--id', id, '--confirm']);
}

async function syncReview(asc, packet, access, { apply, submit }) {
  const target = await readTarget(asc, packet);
  let detailID = target.detail?.id;
  const fields = await reviewFields(asc, packet, access, target.detail);
  const change = !matches(target.detail, fields);
  const video = await attachment(asc, detailID, packet);
  checkPartner(access);
  console.log(JSON.stringify({ version: packet.version, build: target.build, alex: 'invitation-ready',
    reviewDetails: change ? (detailID ? 'update' : 'create') : 'verified', video, apply, submit }));
  if (!apply) {
    console.log('\n' + packet.notes.slice(0, -access.footer.length));
    return;
  }

  if (change) detailID = await writeDetail(asc, target, fields);
  if (video === 'missing') {
    await asc(['review', 'attachments-upload', '--review-detail', detailID, '--file', packet.video]);
  }
  await verifyAttachment(asc, detailID, packet);
  const saved = await readTarget(asc, packet);
  check(saved.versionID === target.versionID && saved.buildID === target.buildID && saved.detail?.id === detailID
    && matches(saved.detail, fields), 'ASC readback did not match the build, notes or credentials. Check App Review Information.');
  console.log('Verified the build, review notes, credentials and video in ASC.');
  if (!submit) return;
  checkPartner(access);
  await submitVersion(asc, saved.versionID);
  console.log('Submitted the verified build for review with manual release.');
}

export async function appReview(directory = reviewDirectory, flags) {
  let temporary;
  let failure = 'Check access.json and review.mp4 in the private directory, and ios/app-store/review.json.';
  try {
    directory = await realpath(directory);
    const access = await readAccess(directory);
    access.footer = '\nInbox  ' + access.webmail + '\nPurchase address  ' + access.purchase;
    const source = join(directory, 'review.mp4');
    check((await lstat(source)).isFile(), 'Use a local review.mp4 file.');
    // Hash and upload a single private snapshot, even if the editor replaces the original.
    temporary = await mkdtemp(join(tmpdir(), 'paeonia-review-'));
    const video = join(temporary, 'review.mp4');
    await copyFile(source, video, constants.COPYFILE_FICLONE);
    const packet = await reviewPacket(video, access.footer);
    failure = 'Private ASC operation failed. Check the version, App Review Information, attachments and submission status before retrying.';
    await withAsc(asc => syncReview(asc, packet, access, flags), { readOnly: !flags.apply, sensitive: true });
  } catch (error) {
    throw new Error(error instanceof Refused ? error.message : failure);
  } finally {
    if (temporary) await rm(temporary, { recursive: true, force: true });
  }
}
