# Paeonia film

`blender/` renders Paeonia's 29.5-second promotional film at 886 x 1920 and 30 fps, in English (`en-US`) and Norwegian (`no`). That is App Store Connect's app preview size for every iPhone from 5.8 to 6.9 inches, and the same file works for social media. `blender/phone3d.py` renders the phones in Blender, `blender/showcase.py` draws everything else with skia-python and writes the mp4, and `blender/timeline.py` holds what both share. Their docstrings list the flags and outputs.

## Before the first render

You need Blender 5.3 at `/Applications/Blender.app`, `uv` and `ffmpeg`, and the music at `video/blender/music.mp3` (the URL is in `showcase.py`). Its license forbids redistributing the file, so git ignores it.

The captures and recordings go in `ios/ASConnectScreenshots/<version>/raw/<locale>/`, from `scripts/capture-app-store-screenshots.py` and its `--record` mode. The events each recording must carry are listed beside its cut in `FOOTAGE` in `timeline.py`, and a missing one stops both scripts. Without real captures, `showcase.py --placeholders <dir>` writes marked stand-ins to render with through `--captures`.

## Recording on the iPhone

A busy Mac makes a simulator stutter, which shows as frozen stretches in the film, so the recordings come from the developer's iPhone (`--record --device`). What the script's docstring does not say:

- The phone needs a build that reaches this Mac's local backend: `scripts/local-backend --host <address>` with an address the phone reaches, such as `ipconfig getifaddr en0`. In November 2026 the phone reached the Mac over the home network but not over Tailscale. Install with `scripts/devices install iphone` and `PAEONIA_DEVICES_ALLOW_LOCAL_BACKEND=1`, and sign in with `scripts/sim-sign-in iphone first`. The ticket works only while the app is signed out. Clerk's `+clerk_test` addresses fail on a phone, because Clerk receives the `+` as a space.
- Seed with `scripts/app-store-content --question-film`, add `question-snow.jpg` to the phone's photos, and switch the keyboard language once per locale. Seed and record on the same day, and stop the app before you seed. A reseed after midnight leaves an extra day that the swipe lands on.
- Record 02-question on a simulator, not the iPhone. On the phone, `agent-device type` reaches the app as a hardware keyboard, so iOS hides the on-screen keyboard after the first letter. Record it when `ios-agent status` shows no build and the load is low. Look at every take: a Norwegian phone take in November 2026 left out the earlier day, so both films use simulator takes of 02-question.
- The status bar strip `scripts/assets/app-store/status-bar-iphone.png` fits one phone width. For another, boot a temporary simulator of that model with the status bar of `prepare()`, an `en_US` locale and dark Settings open, take a screenshot, and turn its top 200 rows into white with the brightness as alpha: `ffmpeg -i shot.png -filter_complex "[0]crop=iw:200:0:0,format=gray[a];color=white:s=<width>x200,format=rgba[c];[c][a]alphamerge" -frames:v 1 status-bar-iphone.png`. Delete the simulator afterwards.
- Afterwards, delete `ios/local.xcconfig`, reinstall with `scripts/devices install iphone`, delete the photo and release the phone.

## Render only what changed

`phone3d.py` keeps one PNG per frame in `video/blender/out/layer-<locale>/`. A full render takes about 18 minutes per language and a partial one about a second per frame. `showcase.py` always composites the whole film, in about 2 minutes per language. Run each command once per language.

| What changed | What to run |
|---|---|
| Headlines, tap dots, lifted cards, the end card, the music cut | Only `showcase.py` |
| A new take, a new still, or the cut of one recording | `phone3d.py --screen <name>`, then `showcase.py` |
| The camera table or a phone's poses | `phone3d.py --stills <range>` across the changed keys and their neighbours, then `showcase.py` |
| The phone model, the lights, the frame size, or a scene start that moves later scenes | A full `phone3d.py` |

After a partial render, look at frames on both sides of the range, since a change that reached further shows there as a jump. `showcase.py --preview --still $(seq 0 15 884)` gives a contact sheet of the pacing.

## When the captures change

Every part of a capture that lifts off the glass or gets strokes is a box in `REGIONS` in `timeline.py`, in capture pixels. Check them against new captures and render the 3D layer again. The `widget canvas` box must match to the pixel, because the replayed strokes hand over to the capture's own pixels. `showcase.py --fit` measures it, and `--check` enforces the timing rules. After a `.pkdrawing` in `scripts/assets/app-store/` changes, export its strokes again with `swift scripts/app-store-drawing.swift --strokes <file>`.

## The website

paeonia.no plays the film below the hero. After a full render of both languages, run `scripts/marketing-film` to make the 3 MB copies and posters in `marketing/static/film/`. Pass one locale after rendering only that one, or an older render replaces the site's copy of the other. In a worktree, point `PAEONIA_FILMS` at the main checkout's `video/blender/out`.

## Other assets

`brand/` holds Apple's App Store badges. Headlines, colours and font come from `scripts/assets/app-store/paeonia-3d.json`, shared with the App Store screenshots.
