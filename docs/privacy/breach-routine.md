# Personal data breach routine

GDPR Art. 33 and 34. Version 2, 21 November 2026. Version 3, 14 December 2026, covers end-to-end encrypted content.

A breach is any event where personal data in Paeonia is lost, changed, or seen by someone who should not see it, such as a break-in on the server, a leaked key or backup, or a bug that shows one couple's content to someone else.

## Who assesses

Hjalmar Karlsen, the controller, assesses every suspected breach himself. The 72 hours start when he becomes aware of it. He hears of one in three ways:

- The watchdog on the server emails him when `api.paeonia.no` fails, the backend is unhealthy, a backup failed or is too old, a PostHog delete keeps failing, and on signs of an intrusion: an SSH login from outside the private network, changed keys, accounts or secret files, a new public port, or an export nobody announced (`/srv/backup/watchdog.sh`, described in `docs/backend/operations.md` under "Hosted deployment").
- A user writes to contact@paeonia.no or support@paeonia.no, or sends a report in the app. A push tells the operator which kind of report is waiting. He reads it in the admin area.
- A processor notifies him under its agreement.

## What to do

1. Stop it. Take the server off the network or replace the leaked key (`npx convex env set`, and `../scripts/wrangler secret put` from `relay/` for the relay). If the way in may be the T3 Code server on `down-south`, stop it with `systemctl --user stop t3code` as `administrator`, which also closes its Cloudflare tunnel.
2. Save the backend logs before a restart clears them (`sudo -n docker logs convex-backend-1`).
3. Find out whose data, which data, for how long, and whether it left the server. For problem reports, check the messages, screenshots and device settings. For a PostHog incident, check the usage statistics linked to each affected account and any crash reports still held from older builds.
4. Decide the risk to the people. Intimate content, a location or a report reaching the wrong person is a high risk. An outage with no data lost or seen is logged only. End-to-end encrypted content that leaked without a key to it is unintelligible to the reader, so for that content the people need not be told (Art. 34(3)(a)). The leak is still a breach, the register needs the evidence that no key leaked, and the readable data in the same leak is judged on its own: metadata, support data, report evidence, content from before encryption, and everything in the legacy environment. A leaked app signing key or a tampered app build can reach content on the phones, so treat it as high risk.
5. Write it in the register.

## Telling Datatilsynet

Notify within 72 hours unless the breach is unlikely to put anyone at risk. Paeonia is run by a private person with no organisation number, and the Altinn form "Melding om brudd på personopplysningssikkerheten" needs one. So send the notice by email to postkasse@datatilsynet.no, with the same content the form asks for, and keep the sent mail in the register. If email is down, send it by post to Datatilsynet, Postboks 458 Sentrum, 0105 Oslo, and phone 22 39 69 00 to say it is coming. Once Paeonia is registered as an enkeltpersonforetak, use the Altinn form instead.

The notice says what happened, how many people and which kinds of data, the likely consequences and what has been done. Send what is known within the deadline and say that more follows. A late notice must give the reason for the delay.

## Telling the people

Tell them without delay when the risk to them is high. Use both channels, so the notice reaches people who turned notifications off, were banned or deleted the app.

- Push. `admin:operator_send_breach_notice` sends one push to every phone of every account, in English and Norwegian. The push opens the app, which has no screen for it, so the body says where to read more. It shows on a lock screen, so it names no detail of anyone's data.
- Email. `admin:operator_list_account_emails` lists every account's address from Clerk. Send the notice by hand from contact@paeonia.no with the addresses in Bcc. Apple's hidden addresses accept mail from it.

`docs/backend/operations.md` under "Breach notice" has the exact commands and limits. Where one partner's safety is at stake, write to that person alone instead.

## The register

Art. 33(5) requires a register. Keep it outside the repository, with one entry per event, including those not notified. Each entry has the time of discovery, what happened, the data and people affected, the risk decision and its reason, when Datatilsynet and the people were told, and what changed afterwards.
