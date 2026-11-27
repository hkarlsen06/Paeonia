---
name: paeonia-libraries-dev
description: Libraries.dev effects in the Paeonia iOS app. Use to add another product from the package (border beam, thinking orbs, voice glow or ring, bot avatars, metal fx), to play or retune a distortion wave, to update the pinned Libraries.dev commit, or to verify one of its effects.
---

# Libraries.dev in Paeonia

Libraries.dev (`https://github.com/Jakubantalik/Libraries.dev`) is one Swift package of SwiftUI effects drawn with Metal shaders. Most products are shader effects, SwiftUI views passed through `.layerEffect` or `.colorEffect`, and that drives most rules below. `ThinkingOrbsKit` is the exception. It draws with `Canvas` in a `TimelineView`, so the shader rules and the Metal toolchain do not apply to it.

## The package

- Read a port's README (`packages/<name>/ports/ios/<Kit>/README.md` in Xcode's checkout under `DerivedData/Paeonia-*/SourcePackages/checkouts/Libraries.dev/`) and its Swift source before you design with an effect.
- The code is MIT. The ML model files (`Magnet.mfxl`, `VoicePosition.mfxl` and the voice emotion models) are under `LICENSE-MODEL.md`, which allows them only in personal or non-commercial apps without a Pro or Business plan. Paeonia is paid, so ask the developer before you ship any model file.
- The package follows branch `main`, and `Package.resolved` pins the commit. Stay on the branch, because the repo's semver tags predate its Swift manifest.

## Adding a product

1. Read the port's README and source. Note any side or content it takes that could hold a UIKit-backed view, any model file it loads, and how it starts and ends.
2. Link the product to the PaeoniaApp target only. In `project.pbxproj`, copy the `DistortionWavesKit` entries (a `PBXBuildFile` in the app's Frameworks phase and an `XCSwiftPackageProductDependency` in its `packageProductDependencies`), with the next free ID in the `2A2D0B..2FE7000000A7BE1A` series. `Package.resolved` does not change.
3. Build with `./scripts/xcode-build-agent.sh`. Until the first build resolves the product, `scripts/app-typecheck` reports `no such module`.

## Updating the pin

1. Read what changed upstream for the ports in use, such as `gh api 'repos/Jakubantalik/Libraries.dev/commits?path=packages/distortion-waves'`.
2. Move the revision in `Package.resolved` and build.
3. Run `ios/Scripts/collect-package-licences.py` and commit `PackageLicences.txt`. `scripts/check-repo-rules.mjs` fails while that list and the pins differ.
4. Record every effect in use again (see Verifying), because tuned values can look different on a new commit.

## Shader rules

- SwiftUI cannot pass UIKit-backed views or materials through a shader, so they vanish from the effect. That covers every `UIViewRepresentable` (the PencilKit canvas, MapLibre, camera and video previews, the crop view), the navigation and tab bars, and `.material` or glass backgrounds. Give an effect plain SwiftUI with an opaque background, or a picture of the screen from `PaeoniaAppWindow.snapshot(of:)`.
- A kit can mount the views you give it several times. `DistortionWave` keeps three copies of each side plus a hidden warm-up stage. A view that owns a view model, `.task` work, a live connection or a PencilKit canvas would run that many times, so pass a picture or a static view.
- `swift build` and `scripts/swift-typecheck` never compile shaders, so check an effect only through the Xcode wrappers.
- A kit compiles its shaders the first time it draws. On the simulator the first send after launch waited about 0.35 s before the wave moved. `Shader.compile(as:)` would prewarm it, but the shaders sit in the kit's bundle, so that needs a change upstream.

## Distortion waves

- **Playing one.** Call `@Environment(\.screenWave)` with the frame the wave starts from, in global coordinates, and a `DistortionWaveStyle`. `PaeoniaScreenWaveHost` (`PaeoniaScreenWave.swift`) runs it over a picture of the whole window and handles Reduce Motion, VoiceOver, touches, resizes and corners. Callers pick only the style, and may pass `onEnd`, which runs after the fade however the wave ended.
- **Why the root host.** A council of three models chose it on 2026-11-18, after the developer rejected a wave that stopped under the navigation bar. A wave inside a screen stops at the bars. An overlay on a `NavigationStack` misses the tab bar. A window of its own has no guaranteed order against the call overlay's window, which sits at `.normal + 1`. A `fullScreenCover` sets `PaeoniaAppWindow.isCovered`, which the presence pill and chat slide-over read. Hiding the bar resizes the drawing canvas, which rescales the drawing.
- **Where to call it.** Call it from the state that means the action began, not from the tap. The drawing screen calls it from `.onChange(of: viewModel.delivery)` on `.sending`, so a drawing too big to send shows its error without a wave over it. Call it only from screens on the app's root, because a sheet draws above the root and the wave would play under it. A flow that moves on once the action finishes waits for `onEnd`, or its next screen plays its entrance under a picture of the old one. The kit reports the end about a second after the visible wave fades, so such a flow sits still for that second. An action that ends by closing its sheet sets a flag on success and plays the wave from the sheet's `onDismiss`, from the screen underneath, as `HomeStoriesStrip` does after a story is posted.
- **Haptics.** The host starts the wave's haptic with the animation and times it from the style (`ScreenWaveHaptics`). `screenWave(...)` returns `true` when a wave played, and the caller then plays no haptic of its own for that action, because one that comes when the network finishes lands after the wave and feels detached. Any new effect's haptic follows the same rule. Make the release the strongest moment. A build-up above about half strength, or one that runs right up to the release, masks the release, and the developer felt that as anticlimactic. Haptics play only on a device, so the developer judges the feel on their iPhone. The host also plays `GameSound.wave` in the same `onAppear`, started `soundRelease - anticipation` seconds into the file so its release lands on every style's launch, and fades it out when the wave ends.
- **Styles.** Keep a feature's tuned style as a static `DistortionWaveStyle` in the feature, as `widgetDrawingSend` is in `WidgetDrawingSendWave.swift`. The host fills the window, so a `.center` ring takes the full-screen lengths of `DistortionWaveStyle(type: .vertical)`, as `storyPosted` does. The kit's `.center` preset scales them to 0.6 for a 500 pt sheet.
- **Length.** A touch ends the wave, and nothing else in the app takes touches until then, so keep a style near 2 to 2.5 s. Its length is `anticipation + max(travel * 0.6, linger + rimFade, linger + hairlineLinger + hairlineFade, particleLife)`. The kit's `.vertical` default is 3.6 s.
- **Writing a host or a new overlay.** These each cost a recording on 2026-11-18. `onGeometryChange` placed after `.ignoresSafeArea` reports the frame before the expansion, so measure inside it. `DistortionWave` animates when `isRevealed` changes, so mount it at `false` and flip it in `onAppear`. `UIWindow.effectiveRadius(corner:)` returns 0, while a view that fills the window with `.containerConcentric()` corners returns the screen's radius.

## Thinking orbs

- The kit draws grey dots, white on `.dark` and black on `.light`. Pass `theme: .dark` and tint with `.colorMultiply(.paeoniaAccentPrimary)`, or `.paeoniaPartnerTwo` next to the partner's photo. To choose a state, render all nine headless with the kit's `snapshot.sh` on a copy of the port in the scratchpad.
- The kit labels each orb in English ("Thinking…"), so hide it with `.accessibilityHidden(true)` and let the text next to it speak.
- The `.px20` preset reads at 20 pt, but its `.connecting` is a few loose dots there. Use the `.px64` web with `displaySize` for a small web, which keeps its lines down to about 40 pt.
- An orb behind a round photo shows only its rim. Make it about 1.75 times the photo's width, as `CallIdentity` does, and remove any disc or glow behind the photo while the orb shows, because a second ring competes with the dots.

## Voice glow

`VoiceGlowKit` is an overlay drawn over the recording bar, not a shader, so the bar's glass stays. Drive it with `levelProvider: recorder.liveLevel`, never the kit's `VoiceMeter`. The meter runs its own audio engine and sets its own session category, which would fight `DailyVoiceAudioSession` and the `AVAudioRecorder` that records the take. On the simulator the Mac's microphone feeds the recorder, so `say` during a take shows the glow rise.

## Border beam

`BorderBeamKit` runs inside the one Ultimate Tic-Tac-Toe board my move goes to. A free choice shows no beam until I pick, because nine beams look busy and cost nine times the drawing. The kit has no palette in the players' colors, so the board uses `.mono` at `brightness: 3`, tinted with `.colorMultiply` and added with `.plusLighter`. One rotate-family beam is too faint over the board's outline, and that family caps `strength` at 1 and ignores `tuning`, so the view stacks three copies and drops the outline to 0.6 under them. It draws at its on-screen size and is scaled back down, because the kit sizes its ring in points. The kit ignores Reduce Motion, so the view passes `active: false` then. To try a look without an app build, copy the port to the scratchpad, render a mock board in its tests with `ImageRenderer` and `\.beamFrozenTime`, and run `xcodebuild test -scheme BorderBeamKit -destination 'platform=macOS'` with the Xcode that `scripts/lib/paeonia-xcode.sh` selects.

## Verifying

Record every effect you add or retune on the simulator, and check smoothness on the developer's iPhone. [verification.md](verification.md) has the recipe.
