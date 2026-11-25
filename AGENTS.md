# Paeonia

- Paeonia hasn't launched. There are no users, and the hosted backend holds only my test data. Make breaking changes freely and update every caller in the same change. Write no backward-compatibility code: no support for old builds, aliases, dual reads or writes, migrations or backfills. Wipe or edit test data that no longer fits. Docs that say "production" or "release" mean the future App Store launch.
- Deploying local `main` to the hosted backend and editing its data are pre-approved; mention it in your summary. Test a branch on a local backend.
- Never silently drop a user's content. Only an explicit user action (deleting, leaving the relationship, signing out) removes local data. This is about the app at runtime, not today's test data.
- I name screens the way users see them (Us, Chats, Games, More). Look them up in `docs/implementation-map.md`, because code names differ: Us is `PairedHomeView`, which code calls Home.
- Other agents edit, stage and commit in this checkout at the same time. Touch only your own files and hunks.
- Work in your thread's T3 worktree. A thread on the project root (`t3_worktree_status` says `attached: false`) moves into one with `t3_worktree_handoff` before its first edit.
- Build and test iOS only through `scripts/xcode-build-agent.sh` and `scripts/xcode-test-agent.sh`, because every agent on this Mac shares one Xcode queue. Load `paeonia-ios-checks` first to size the check.
- Add a test only when I ask or `paeonia-tests` requires one.
- Project setup mirrors Tidex (`~/repo/Tidex`). Ask me before adding a generated Xcode project, another build system or package manager, or a different deploy flow. The marketing site's SvelteKit stack is an agreed exception.
- When I correct the same mistake twice, encode the fix as a check: a structure that makes it impossible, then a type, then a rule in `scripts/check-repo-rules.mjs` whose error names the fix. Prove the check fails on the past mistake.
