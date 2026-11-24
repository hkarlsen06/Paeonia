# Media storage and partner names

Read this guide before changing Convex file uploads, signed media URLs, storage quotas, or partner display names.

## Media storage

- Files live in Convex file storage. `media_assets` keeps its SQL columns, and `storage_id` holds the `Id<"_storage">` once the upload finishes.
- `create_pending_media_upload` returns the SQL reservation fields plus `upload_url` from `ctx.storage.generateUploadUrl()`. The app POSTs the bytes there and passes the returned `storageId` to `finalize_media_upload` as `p_storage_id`. Finalize checks size and content type against `ctx.db.system.get(storageId)` before accepting.
- An upload URL takes a file of any size, so each one costs a token (`mediaUpload`, or `profilePhotoUpload` for a profile photo), replays included, and a finalized reservation comes back without one. A person with no bytes left in the daily `mediaBytes` bucket gets `53300` instead of a URL, so the phone waits before it uploads. A person holds at most 100 unfinished reservations, and a new profile photo reservation deletes their earlier unfinished one. `finalize_media_upload` takes the file's size from the daily `mediaBytes` bucket, adds it to the owner's total in `media_storage_usage`, and refuses with `53300` past `MEDIA_STORAGE_LIMIT_BYTES` (`lib/mediaStorage.ts`). Code that deletes a finalized file's storage calls `releaseStoredMediaBytes`, as `deleteQueuedMediaStorage` does. A profile photo holds at most 1.5 MB, what the app's `ImageCompressor` sends. A reservation lasts at most two hours, and a Convex upload URL takes any number of files until it runs out, so the orphan sweep deletes unfinalized files from three hours old. A profile photo nothing uses is deleted after a day, and a deleted asset with no couple loses its row with its file.
- Convex storage URLs never expire, so do not hand them out. `get_media_signed_url` returns the SQL function's rows, each with an added `signed_url` string. The SQL version returned only the authorized bucket and path, and the app then asked Supabase Storage to sign it. `signed_url` points to the `GET /media` HTTP action with `asset`, `exp`, and an HMAC-SHA256 `sig` signed with the `PAEONIA_MEDIA_URL_SECRET` environment variable. The action verifies the signature and expiry, then streams the blob. Use the expiry the app asked for (`p_expires_in_seconds` or the SQL equivalent), capped at the old limit.
- Hosted origins: client API `https://api.paeonia.no` (`CONVEX_CLOUD_URL`), HTTP actions `https://actions.paeonia.no` (`CONVEX_SITE_URL`). Build signed URLs from `process.env.CONVEX_SITE_URL`.

## Partner names

A member can give their partner a nickname (`couple_members.partner_nickname`). It is private: only the member who set it reads it, and the partner is never told. A new field or function that names the partner must respect it.

- Any push title, push body, widget payload or API field that puts a partner's name in front of a viewer gets the name from `nameForViewer(ctx, viewerUserId, subjectUserId)` in `lib/partnerNames.ts`. It returns the viewer's nickname for the subject, otherwise the subject's own name, otherwise null. Use `nameAndSourceForViewer` when the client must know which one it got. `notificationAlertTitle` takes the recipient for this reason.
- Do not read `profiles.display_name` for this. `partnerNames.test.ts` reads the source of every file under `convex/` and fails when a file outside its `MAY_READ_DISPLAY_NAME` list mentions `display_name`. That list holds a reason for each file (the user's own profile, operator tools, the invite preview before a couple exists). Add a file there only when it never shows a partner's name to a partner.
- A name in an API result is a viewer-specific field, so name it for what it holds and keep the raw account name under another key (`partner_account_name`). Do not add a `display_name` key to a result for a partner.
- The nickname ends with the relationship. `endRelationshipForPair` clears it for both members, which covers leaving, blocking, reporting, bans and account deletion. The couple cleanup and purge clear it again.

