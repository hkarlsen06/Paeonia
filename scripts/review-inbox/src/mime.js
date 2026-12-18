// A small reader for the mail this inbox gets: Clerk's sign-in codes and plain messages. It finds
// the first text/plain and text/html parts, decodes base64 and quoted-printable bodies and encoded
// header words, and skips attachments.

export async function parseMail(raw) {
  const source = binary(new Uint8Array(await new Response(raw).arrayBuffer()));
  const { headers, body } = split(source);
  const parts = { text: null, html: null };
  walk(headers, body, parts);
  return { subject: header(headers.get('subject')), from: header(headers.get('from')), text: parts.text, html: parts.html };
}

function binary(bytes) {
  let out = '';
  for (let i = 0; i < bytes.length; i += 8192) out += String.fromCharCode(...bytes.subarray(i, i + 8192));
  return out;
}

function text(binaryString, charset) {
  const bytes = Uint8Array.from(binaryString, (c) => c.charCodeAt(0));
  try {
    return new TextDecoder(charset || 'utf-8').decode(bytes);
  } catch {
    return new TextDecoder('utf-8').decode(bytes);
  }
}

function split(source) {
  const gap = source.search(/\r?\n\r?\n/);
  const head = gap < 0 ? source : source.slice(0, gap);
  const body = gap < 0 ? '' : source.slice(gap).replace(/^\r?\n\r?\n/, '');
  const headers = new Map();
  for (const line of head.replace(/\r?\n[ \t]+/g, ' ').split(/\r?\n/)) {
    const colon = line.indexOf(':');
    const name = line.slice(0, colon).trim().toLowerCase();
    if (colon > 0 && !headers.has(name)) headers.set(name, line.slice(colon + 1).trim());
  }
  return { headers, body };
}

function param(value, name) {
  const match = value.match(new RegExp(`(?:^|;)\\s*${name}\\s*=\\s*(?:"([^"]*)"|([^;\\s]+))`, 'i'));
  return match ? (match[1] ?? match[2]) : null;
}

function walk(headers, body, parts) {
  const type = headers.get('content-type') ?? 'text/plain';
  const kind = type.split(';')[0].trim().toLowerCase();
  if (/^attachment/i.test(headers.get('content-disposition') ?? '')) return;
  if (kind.startsWith('multipart/')) {
    const boundary = param(type, 'boundary');
    if (!boundary) return;
    for (const chunk of body.split(`--${boundary}`).slice(1)) {
      if (chunk.startsWith('--')) break;
      const part = split(chunk.replace(/^[ \t]*\r?\n/, ''));
      walk(part.headers, part.body.replace(/\r?\n$/, ''), parts);
    }
    return;
  }
  const slot = kind === 'text/plain' ? 'text' : kind === 'text/html' ? 'html' : null;
  if (!slot || parts[slot] !== null) return;
  parts[slot] = text(decodeBody(body, headers.get('content-transfer-encoding')), param(type, 'charset'));
}

function decodeBody(body, encoding = '') {
  switch (encoding.trim().toLowerCase()) {
    case 'base64':
      return atob(body.replace(/[^A-Za-z0-9+/=]/g, ''));
    case 'quoted-printable':
      return body.replace(/=\r?\n/g, '').replace(/=([0-9A-Fa-f]{2})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
    default:
      return body;
  }
}

// RFC 2047 words such as =?UTF-8?Q?Hei_der?=, with the space between two words dropped.
function header(value) {
  if (!value) return '';
  return text(value, 'utf-8')
    .replace(/(=\?[^?]+\?[QqBb]\?[^?]*\?=)\s+(?==\?)/g, '$1')
    .replace(/=\?([^?]+)\?([QqBb])\?([^?]*)\?=/g, (_, charset, mode, data) =>
      text(
        mode.toUpperCase() === 'B'
          ? atob(data)
          : data.replace(/_/g, ' ').replace(/=([0-9A-Fa-f]{2})/g, (__, hex) => String.fromCharCode(parseInt(hex, 16))),
        charset,
      ),
    );
}
