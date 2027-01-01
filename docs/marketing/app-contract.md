# Marketing app contract

What `marketing/` must serve for the iOS app to work. `paeonia.no` is the public site and the Universal Link domain. Sign-in runs through Clerk, so no OAuth callback lives here.

## Routes the app depends on

- `/privacy`, `/terms`, `/support` and `/accessibility` are stable URLs the App Store and the app link to. The policy and terms must match shipped behavior. Review `/accessibility` with `docs/release/accessibility.md` before publishing accessibility metadata.
- `/join/<code>` is the invite link. The static `/join/` page never reveals invite details, because preview and acceptance belong in the app and backend. `functions/join/[code].js` serves that page with the invite link in Safari's Smart App Banner, so Open hands the invite to the app.
- `/.well-known/apple-app-site-association` must answer 200 over HTTPS with `application/json` and no redirect. Update it in the same change as any new Universal Link route in the app.

No app-required endpoint may depend on a server runtime other than these Pages Functions. OAuth secrets, app data, invite lookup, and relationship or subscription state never live here.

## Cloudflare Pages

The root `wrangler.toml` overrides the dashboard, so change the output directory there. Keep the root `functions/` a real directory, because Wrangler resolves bundle paths wrongly through a symlink. Deploy from the repository root with `bun run pages:deploy:marketing`.

The dev server (`bun run dev`) does not read `_redirects` or run `functions/`, so `/join/<code>` and the unprefixed legal URLs only work on Cloudflare. To test them, build and run `scripts/wrangler pages dev` from the repository root.

After a deploy:

```bash
curl -i https://paeonia.no/.well-known/apple-app-site-association   # 200, application/json
curl -I https://paeonia.no/join/test-code                            # a page, not a 404
curl -I -H 'Accept-Language: nb' https://paeonia.no/privacy          # redirect to /no/privacy/
```
