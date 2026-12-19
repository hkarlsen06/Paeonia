# Review inbox

App Review signs in with emailed codes, so the reviewer needs an inbox it can open by itself. https://review.paeonia.no is that inbox: a Cloudflare Worker that keeps mail sent to any `@review.paeonia.no` address for 45 days and shows it after a login.

- Cloudflare Email Routing handles only the `review.paeonia.no` subdomain. Its catch-all rule sends that mail to the Worker. `paeonia.no` itself keeps its iCloud mail records; check they are unchanged after any Email Routing change.
- The secret `ACCOUNTS` holds login names and passwords. A login sees mail to `<name>@review.paeonia.no` and `<name>-*@review.paeonia.no`. Apple gets `appreview` (the reviewer, plus an `appreview-` address for the purchase account). Rehearsals use their own login, so they never see Apple's invitation.
- `ADMIN_TOKEN` guards `/admin/messages`. POST `{to, from, subject, text}` there to deliver Alex's invitation without real mail. GET lists every message.
- Deploy from this directory with `../wrangler deploy`. It has no dependencies; `src/mime.js` reads the mail. Set secrets with `../wrangler secret put <NAME>` from a file on stdin, never as arguments.
- Clerk stops sending to an address that bounced. Its logs then show `email.dropped` for that address. Use a fresh address rather than retrying one. `rehearsal@` is one of these, so rehearsals sign in with a `rehearsal-` address.
- Messages have no delete button. Remove a stale code before a review with `../wrangler kv key delete <key> --namespace-id=<MAIL id> --remote`, taking the key from the admin list.
