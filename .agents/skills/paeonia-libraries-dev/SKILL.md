---
name: paeonia-libraries-dev
description: Libraries.dev effects in the Paeonia iOS app. Use to add another product from the package (border beam, thinking orbs, voice glow or ring, bot avatars, metal fx), to update the pinned Libraries.dev commit, or to verify one of its effects.
---

# Libraries.dev in Paeonia

Libraries.dev (`https://github.com/Jakubantalik/Libraries.dev`) is one Swift package of SwiftUI effects. Most are Metal shader effects, which drive the rules below. `ThinkingOrbsKit` draws with `Canvas`, so the shader rules do not apply to it.

## The package

- Read a port's README (`packages/<name>/ports/ios/<Kit>/README.md` in Xcode's checkout under `DerivedData/Paeonia-*/SourcePackages/checkouts/Libraries.dev/`) and its Swift source before you design with an effect.
- The code is MIT. The ML model files (`Magnet.mfxl`, `VoicePosition.mfxl` and the voice emotion models) are under `LICENSE-MODEL.md`, which allows them only in personal or non-commercial apps without a Pro or Business plan. Paeonia is paid, so ask the developer before you ship any model file.
- Stay on branch `main`, because the repo's semver tags predate its Swift manifest.

## Adding a product

1. Note any side or content the port takes that could hold a UIKit-backed view, any model file it loads, and how it starts and ends.
2. Link the product to the PaeoniaApp target only, the way `project.pbxproj` links `BorderBeamKit`.

## Updating the pin

1. Read what changed upstream for the ports in use, such as `gh api 'repos/Jakubantalik/Libraries.dev/commits?path=packages/border-beam'`.
2. Move the revision in `Package.resolved` and build.
3. Record every effect in use again (see Verifying), because tuned values can look different on a new commit.

## Shader rules

- SwiftUI cannot pass UIKit-backed views or materials through a shader, so they vanish from the effect. That covers every `UIViewRepresentable` (the PencilKit canvas, MapLibre, camera and video previews, the crop view), the navigation and tab bars, and `.material` or glass backgrounds. Give an effect plain SwiftUI with an opaque background, or a picture of the screen from `PaeoniaAppWindow.snapshot(of:)`.
- A kit can mount the views you give it several times. A view that owns a view model, `.task` work, a live connection or a PencilKit canvas would run that many times, so pass a picture or a static view.
- `swift build` and `scripts/swift-typecheck` never compile shaders, so check an effect only through the Xcode wrappers.

## Touch handling

Keep decorations out of hit testing. Use PaeoniaWindowTouches to end an effect on the same touch that operates the live control. Drawing and story sends used to cover the whole window with a snapshot. A tap dismissed that picture and the person had to tap again. Keep confirmations on the live screen and advance on a successful save.

## Thinking orbs

- The kit draws grey dots, white on `.dark` and black on `.light`. Pass `theme: .dark` and tint with `.colorMultiply(.paeoniaAccentPrimary)`, or `.paeoniaPartnerTwo` next to the partner's photo. To choose a state, render all nine headless with the kit's `snapshot.sh` on a copy of the port in the scratchpad.
- The kit labels each orb in English ("Thinking…"), so hide it with `.accessibilityHidden(true)` and let the text next to it speak.
- The `.px20` preset reads at 20 pt, but its `.connecting` is a few loose dots there. Use the `.px64` web with `displaySize` for a small web, which keeps its lines down to about 40 pt.
- An orb behind a round photo shows only its rim. Make it about 1.75 times the photo's width, as `CallIdentity` does, and remove any disc or glow behind the photo while the orb shows, because a second ring competes with the dots.

## Voice glow

`VoiceGlowKit` is an overlay drawn over the recording bar, not a shader, so the bar's glass stays. On the simulator the Mac's microphone feeds the recorder, so `say` during a take shows the glow rise.

## Border beam

`BorderBeamKit` runs inside the one Ultimate Tic-Tac-Toe board my move goes to. A free choice shows no beam until I pick, because nine beams look busy and cost nine times the drawing. The kit has no palette in the players' colors, so the board uses `.mono` at `brightness: 3`, tinted with `.colorMultiply` and added with `.plusLighter`. One rotate-family beam is too faint over the board's outline, and that family caps `strength` at 1 and ignores `tuning`, so the view stacks three copies and drops the outline to 0.6 under them. It draws at its on-screen size and is scaled back down, because the kit sizes its ring in points. The kit ignores Reduce Motion, so the view passes `active: false` then. To try a look without an app build, copy the port to the scratchpad, render a mock board in its tests with `ImageRenderer` and `\.beamFrozenTime`, and run `xcodebuild test -scheme BorderBeamKit -destination 'platform=macOS'` with the Xcode that `scripts/lib/paeonia-xcode.sh` selects.

## Verifying

Record every effect you add or retune on the simulator, and check smoothness on the developer's iPhone. [verification.md](verification.md) has the recipe.
