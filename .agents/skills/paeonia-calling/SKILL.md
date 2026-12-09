---
name: paeonia-calling
description: Voice and video calling decisions. Use before any calling work, including Recents, Siri, Contacts, call controls or widgets, screen sharing, sleep mode, asks to talk, planned calls and busy status.
---

# Paeonia calling

Read `docs/features/calling.md` before any calling work. It holds the decisions and their reasons, what is not built, and what no phone has checked yet. The mechanics are in the code and its comments.

- When a calling decision changes, update the doc in the same change. When you build an item under "Not built", move its decision up and delete the item. When a phone check runs, delete it from "Needs a phone".
- Don't record how code works, symbol lists, scenario names or dated history in the doc. Keep a rejected alternative only when its reason stops someone from trying it again.
- The simulator has no camera, so after a change to how the cameras start, stop or wait (`CallCameras`, `CallCameraMedia`, the camera plan) run `CallCameraStressTests`. It plays the call's camera sequences on a fake capture session with a real phone's timings. A new timing bug becomes a sequence or an invariant in `CallCameraRig`.
- Call sounds follow `docs/features/sounds.md` (see `paeonia-games`).
