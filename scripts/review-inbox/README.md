# Review inbox

App Review signs in with emailed codes, so the reviewer needs an inbox it can open by itself. https://review.paeonia.no is that inbox: a Cloudflare Worker that keeps mail sent to any `@review.paeonia.no` address for 45 days and shows it after a login.

- Cloudflare Email Routing handles only the `review.paeonia.no` subdomain. Its catch-all rule sends that mail to the Worker. `paeonia.no` itself keeps its iCloud mail records; check they are unchanged after any Email Routing change.
- The secret `ACCOUNTS` holds login names and passwords. A login sees mail to `<name>@review.paeonia.no` and `<name>-*@review.paeonia.no`. Apple gets `appreview`. [`setup`](../review-partner/README.md#prepare-a-review) adds a missing login, clears the inbox and delivers the invitation. It reads the logins and the admin token from `~/.local/share/paeonia-release/review/`.
- `ADMIN_TOKEN` guards `/admin/messages`. POST `{to, from, subject, text}` there to deliver Alex's invitation without real mail. GET lists every message.
- Deploy from this directory with `../wrangler deploy`. It has no dependencies; `src/mime.js` reads the mail. Set secrets with `../wrangler secret put <NAME>` from a file on stdin, never as arguments.
- Clerk stops sending to an address that bounced. Its logs then show `email.dropped` for that address. Use a fresh address rather than retrying one. `rehearsal@` is one of these, so rehearsals use names such as `rehearsal-2`.
- Messages have no delete button. Remove a stale code by hand with `../wrangler kv key delete <key> --namespace-id=<MAIL id> --remote`, taking the key from the admin list.
