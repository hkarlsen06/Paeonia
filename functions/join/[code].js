import { normalizedInviteCode } from '../../marketing/src/lib/inviteCode.ts';

// Serves the static join page with the invite link in its Smart App Banner, so Open in Safari
// hands the invite to the app. Safari reads the tag from the HTML, so the page can't add it later.
export async function onRequest({ request, env }) {
  const url = new URL(request.url);
  const page = await env.ASSETS.fetch(new URL('/join/', url));
  const code = normalizedInviteCode(url.pathname);
  if (!code) return page;

  return new HTMLRewriter()
    .on('meta[name="apple-itunes-app"]', {
      element(tag) {
        const appID = tag.getAttribute('content');
        tag.setAttribute('content', `${appID}, app-argument=https://paeonia.no/join/${code}`);
      },
    })
    .transform(page);
}
