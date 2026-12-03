# Auth and authorization

- Admins are listed in `lib/admins.ts`. No app user gets more content access than another. The admin area never shows relationship content: an open report shows who reported whom, the reason and the reporter's note, never what was reported. An audit entry about a closed case names the person who sent it, never the person it is about, because `target_user_id` is what the data export follows. A push to admins names only the kind of case.
- In both Clerk instances, turning on "Sign-in with email" also turns on "Sign-up with email".
