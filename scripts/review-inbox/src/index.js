import { parseMail } from './mime.js';

// App Review's inbox. Paeonia signs in with emailed codes, so the reviewer reads them, and Alex's
// invitation, here with the address and password from Sign-in Information. Cloudflare Email Routing
// sends only mail for DOMAIN to this Worker. Messages are kept for 45 days.
//
// ACCOUNTS is a secret JSON object of login names and passwords, such as {"appreview": "..."}. A login
// sees mail to its own address and to its name followed by a hyphen (appreview-buyer@), so a rehearsal
// login never sees Apple's invitation.
const TTL_SECONDS = 45 * 24 * 3600;
const COOKIE = 'review_inbox';
const SECURITY = {
  'cache-control': 'no-store',
  'x-robots-tag': 'noindex, nofollow',
  'referrer-policy': 'no-referrer',
  'x-content-type-options': 'nosniff',
  'content-security-policy':
    "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'",
};

export default {
  async email(message, env) {
    const to = message.to.toLowerCase();
    if (!to.endsWith(`@${env.DOMAIN}`)) {
      message.setReject('Unknown address');
      return;
    }
    const mail = await parseMail(message.raw);
    await save(env, { to, from: mail.from || message.from, subject: mail.subject, text: mail.text?.trim() || plain(mail.html ?? '') });
  },

  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname.startsWith('/admin/')) return admin(request, env, url);
    if (request.method === 'POST' && url.pathname === '/login') return login(request, env);
    if (request.method === 'POST' && url.pathname === '/logout') {
      return redirect('/', `${COOKIE}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax`);
    }
    if (request.method !== 'GET') return new Response('Not found', { status: 404, headers: SECURITY });
    const name = await signedIn(request, env);
    if (!name) return page('Paeonia review inbox', loginForm(url.searchParams.has('wrong')));
    if (url.pathname === '/') return page('Inbox', inbox((await list(env)).filter((m) => owns(name, m.to))));
    const key = decodeURIComponent(url.pathname.slice(1));
    const message = key.startsWith('m:') ? await env.MAIL.get(key, 'json') : null;
    return message && owns(name, message.to) ? page(message.subject || 'Message', view(message)) : redirect('/');
  },
};

async function save(env, { to, from, subject, text }) {
  const at = Date.now();
  // Newest first in KV's lexical listing.
  const key = `m:${String(1e13 - at).padStart(13, '0')}:${crypto.randomUUID()}`;
  const message = { key, at, to, from, subject, text };
  await env.MAIL.put(key, JSON.stringify(message), {
    expirationTtl: TTL_SECONDS,
    metadata: { at, to, from, subject },
  });
  return message;
}

async function list(env) {
  const { keys } = await env.MAIL.list({ prefix: 'm:', limit: 200 });
  return keys.map(({ name, metadata }) => ({ key: name, ...metadata }));
}

async function admin(request, env, url) {
  if (!env.ADMIN_TOKEN || request.headers.get('authorization') !== `Bearer ${env.ADMIN_TOKEN}`) {
    return new Response('Forbidden', { status: 403, headers: SECURITY });
  }
  if (url.pathname === '/admin/messages' && request.method === 'POST') {
    const { to, from, subject, text } = await request.json();
    if (typeof to !== 'string' || !to.toLowerCase().endsWith(`@${env.DOMAIN}`) || typeof text !== 'string') {
      return new Response('Bad message', { status: 400, headers: SECURITY });
    }
    const message = await save(env, { to: to.toLowerCase(), from: String(from ?? ''), subject: String(subject ?? ''), text });
    return Response.json({ key: message.key }, { headers: SECURITY });
  }
  if (url.pathname === '/admin/messages' && request.method === 'GET') {
    const messages = await Promise.all((await list(env)).map(({ key }) => env.MAIL.get(key, 'json')));
    return Response.json(messages.filter(Boolean), { headers: SECURITY });
  }
  return new Response('Not found', { status: 404, headers: SECURITY });
}

const accounts = (env) => JSON.parse(env.ACCOUNTS);

function owns(name, to) {
  const local = to.slice(0, to.lastIndexOf('@'));
  return local === name || local.startsWith(`${name}-`);
}

async function login(request, env) {
  const form = await request.formData();
  const email = String(form.get('email') ?? '').trim().toLowerCase();
  const password = String(form.get('password') ?? '');
  const name = email.endsWith(`@${env.DOMAIN}`) ? email.slice(0, -env.DOMAIN.length - 1) : '';
  const expected = Object.hasOwn(accounts(env), name) ? accounts(env)[name] : null;
  if (expected === null || !(await same(password, expected))) return redirect('/?wrong');
  return redirect('/', `${COOKIE}=${name}.${await sessionMac(env, name)}; Path=/; Max-Age=2592000; HttpOnly; Secure; SameSite=Lax`);
}

/** The signed-in login name, or null. */
async function signedIn(request, env) {
  const cookie = request.headers.get('cookie') ?? '';
  const value = cookie.split(/;\s*/).find((part) => part.startsWith(`${COOKIE}=`))?.slice(COOKIE.length + 1) ?? '';
  const dot = value.lastIndexOf('.');
  const name = value.slice(0, dot);
  if (dot < 1 || !Object.hasOwn(accounts(env), name)) return null;
  return (await same(value.slice(dot + 1), await sessionMac(env, name))) ? name : null;
}

// Changing a login's password signs its browsers out.
async function sessionMac(env, name) {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(accounts(env)[name]), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const mac = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(`session:${name}`));
  return [...new Uint8Array(mac)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

async function same(a, b) {
  const digest = async (value) => new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value)));
  const [x, y] = await Promise.all([digest(a), digest(b)]);
  return x.every((byte, index) => byte === y[index]);
}

function plain(html) {
  return html
    .replace(/<(style|script)[\s\S]*?<\/\1>/gi, '')
    .replace(/<br\s*\/?>|<\/(p|div|tr|h\d)>/gi, '\n')
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/\n{3,}/g, '\n\n')
    .trim();
}

const escape = (value) =>
  String(value).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);

function ago(at) {
  const minutes = Math.round((Date.now() - at) / 60000);
  if (minutes < 1) return 'just now';
  if (minutes < 60) return `${minutes} min ago`;
  if (minutes < 48 * 60) return `${Math.round(minutes / 60)} h ago`;
  return `${Math.round(minutes / 1440)} days ago`;
}

function loginForm(wrong) {
  return `<h1>Paeonia review inbox</h1>
<p>Sign in with the email address and password from App Store Connect.</p>
${wrong ? '<p class="error">That email address or password is wrong.</p>' : ''}
<form method="post" action="/login">
<label>Email address<input name="email" type="email" autocomplete="username" autocapitalize="none" required></label>
<label>Password<input name="password" type="password" autocomplete="current-password" required></label>
<button type="submit">Open inbox</button>
</form>`;
}

function inbox(messages) {
  const rows = messages
    .map(
      (m) => `<a class="row" href="/${encodeURIComponent(m.key)}"><strong>${escape(m.subject || '(no subject)')}</strong>
<span>To ${escape(m.to)} · ${escape(ago(m.at))}</span></a>`,
    )
    .join('');
  return `<header><h1>Inbox</h1><form method="post" action="/logout"><button class="plain">Sign out</button></form></header>
<p>Mail to the review addresses. Reload to see new messages.</p>
${rows || '<p class="empty">No messages yet.</p>'}`;
}

function view(m) {
  // Paeonia's private invitations are paeonia://connect/ links, so the reviewer taps them here to open the app.
  const linked = m.text
    .split(/((?:https|paeonia):\/\/[^\s<>"]+)/)
    .map((part, index) => (index % 2 ? `<a href="${escape(part)}">${escape(part)}</a>` : escape(part)))
    .join('');
  return `<p><a href="/">← Inbox</a></p>
<h1>${escape(m.subject || '(no subject)')}</h1>
<p class="meta">From ${escape(m.from)}<br>To ${escape(m.to)} · ${escape(new Date(m.at).toUTCString())}</p>
<button id="copy" type="button">Copy message</button>
<pre id="text">${linked}</pre>
<script>
document.getElementById('copy').onclick = async (event) => {
  await navigator.clipboard.writeText(document.getElementById('text').innerText);
  event.target.textContent = 'Copied';
};
</script>`;
}

function page(title, body) {
  return new Response(
    `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>${escape(title)}</title>
<style>
body{font:17px/1.45 -apple-system,system-ui,sans-serif;max-width:640px;margin:0 auto;padding:24px 18px;color:#2b1020;background:#fbf3f7}
h1{font-size:26px;margin:0 0 8px}header{display:flex;justify-content:space-between;align-items:center}
label{display:block;margin:14px 0;font-weight:600}input{display:block;width:100%;box-sizing:border-box;margin-top:6px;padding:12px;font:inherit;border:1px solid #c9a3b6;border-radius:10px;background:#fff}
button{font:inherit;font-weight:600;padding:12px 18px;border:0;border-radius:10px;background:#c2306f;color:#fff}
button.plain{background:none;color:#c2306f;padding:8px}
.row{display:block;padding:14px 0;border-bottom:1px solid #ead6e0;color:inherit;text-decoration:none}.row span{display:block;color:#7a5468;font-size:15px}
pre{white-space:pre-wrap;word-break:break-word;background:#fff;border:1px solid #ead6e0;border-radius:10px;padding:14px;font:16px/1.5 ui-monospace,Menlo,monospace}
.meta,.empty{color:#7a5468}.error{color:#b00020}a{color:#c2306f}
</style></head><body>${body}</body></html>`,
    { headers: { ...SECURITY, 'content-type': 'text/html; charset=utf-8' } },
  );
}

function redirect(location, cookie) {
  const headers = { ...SECURITY, location };
  if (cookie) headers['set-cookie'] = cookie;
  return new Response(null, { status: 303, headers });
}
