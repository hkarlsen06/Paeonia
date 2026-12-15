import SwiftUI

struct EncryptionIllustrationView: View {
    private enum Stage {
        case inactive
        case ready(EncryptionIllustration, EncryptionIllustration.Outcome?)
        case failed
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @State private var stage = Stage.inactive
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
                Text(.encryptionIllustrationIntro)
                    .accessibilityIdentifier("encryption.illustration.screen")

                switch stage {
                case .inactive:
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(.commonLoading))
                case let .ready(example, outcome):
                    EncryptionIllustrationCard(example: example, outcome: outcome)
                    controls(outcome)
                case .failed:
                    Text(.encryptionIllustrationFailed)
                        .accessibilityIdentifier("encryption.illustration.failed")
                    Button(action: start) {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                    .accessibilityIdentifier("encryption.illustration.retry")
                }

                Text(.encryptionIllustrationScope)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextPrimary)
            .padding(.vertical, PaeoniaSpacing.space20)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .scrollPosition($position)
        .scrollBounceBehavior(.basedOnSize)
        .paeoniaScreenBackground()
        .navigationTitle(Text(.encryptionIllustrationTitle))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .background {
                clear()
            } else if scenePhase == .active, case .inactive = stage {
                start()
            }
        }
        .onDisappear(perform: clear)
    }

    private func controls(_ outcome: EncryptionIllustration.Outcome?) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if case .opened = outcome {
                differentKeyButton
            } else {
                Button {
                    open(using: .matching)
                } label: {
                    Text(.encryptionIllustrationOpen)
                }
                .accessibilityIdentifier("encryption.illustration.open")
            }

            if outcome == nil {
                differentKeyButton
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
            } else {
                Button(action: start) {
                    Text(.encryptionIllustrationRestart)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .accessibilityIdentifier("encryption.illustration.restart")
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
    }

    private var differentKeyButton: some View {
        Button {
            open(using: .different)
        } label: {
            Text(.encryptionIllustrationDifferentKey)
        }
        .accessibilityIdentifier("encryption.illustration.differentKey")
    }

    private func start() {
        clear()
        guard scenePhase == .active else { return }
        do {
            stage = .ready(try EncryptionIllustration.bundled(locale: locale), nil)
            position.scrollTo(edge: .top)
        } catch {
            fail()
        }
    }

    private func open(using key: EncryptionIllustration.Key) {
        guard scenePhase == .active, case let .ready(example, _) = stage else { return }
        do {
            let outcome = try example.open(example.packet, using: key)
            stage = .ready(example, outcome)
            position.scrollTo(id: EncryptionIllustrationCard.resultID)
            switch outcome {
            case .opened: announce(.encryptionIllustrationOpened)
            case .rejected: announce(.encryptionIllustrationRejected)
            }
        } catch {
            fail()
        }
    }

    private func clear() {
        if case let .ready(example, _) = stage { example.clear() }
        stage = .inactive
    }

    private func fail() {
        clear()
        stage = .failed
        announce(.encryptionIllustrationFailed)
    }

    private func announce(_ message: LocalizedStringResource) {
        var text = message
        text.locale = locale
        AccessibilityNotification.Announcement(String(localized: text)).post()
    }
}

extension EncryptionIllustration {
    @MainActor static func bundled(locale: Locale) throws -> Self {
        let flower = UIImage(resource: .gameHubPeony)
        guard let image = flower.cgImage, let photo = flower.pngData() else {
            throw ContentProtectionError.malformed
        }
        var note = LocalizedStringResource.encryptionIllustrationSampleNote
        note.locale = locale
        return try Self(
            sample: Sample(note: String(localized: note), photo: photo),
            metadata: EncryptedMediaMetadata(
                mimeType: "image/png", fileExtension: "png", width: image.width, height: image.height
            )
        )
    }
}
