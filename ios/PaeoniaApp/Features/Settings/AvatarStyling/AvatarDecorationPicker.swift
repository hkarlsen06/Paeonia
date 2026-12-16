import SwiftUI

/// Pushed from the You tab, and shown in a sheet from the stories on Home.
///
/// Pushed, it works like the nickname screen: while the choice is unsaved, Cancel takes
/// the back button's place, so a stray swipe never drops it. A sheet always shows Cancel,
/// because it has no back button.
struct AvatarDecorationPicker: View {
    let model: AvatarStylingModel
    let name: String
    let photoAssetID: UUID?
    let isSheet: Bool
    @State private var selection: AvatarDecoration
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var banners

    init(model: AvatarStylingModel, name: String, photoAssetID: UUID?, isSheet: Bool = false) {
        self.model = model
        self.name = name
        self.photoAssetID = photoAssetID
        self.isSheet = isSheet
        _selection = State(initialValue: model.decorations.own)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space24) {
                // Over a plain avatar, so a new choice pops in only the decoration and the
                // photo stays still.
                PaeoniaDecoratedAvatar(
                    mediaAssetID: photoAssetID, name: name, tint: .paeoniaMe, size: 104
                )
                .overlay {
                    AvatarDecorationArtwork(decoration: selection, size: 104)
                        .id(selection)
                        .transition(reduceMotion ? .opacity : .paeoniaPop)
                }
                .padding(.vertical, 104 * AvatarDecoration.maximumOutset)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(.avatarDecorationPreview))
                .accessibilityValue(Text(selection.title))

                LazyVGrid(columns: columns, spacing: PaeoniaSpacing.space12) {
                    ForEach(AvatarDecoration.allCases, id: \.self) { decoration in
                        choice(decoration)
                    }
                }
            }
            .padding(.vertical, PaeoniaSpacing.space20)
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth()
        }
        .paeoniaScreenBackground()
        .paeoniaBanner(banners)
        .navigationTitle(Text(.avatarDecorationTitle))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(holdsUnsavedChoice)
        .toolbar {
            if isSheet || holdsUnsavedChoice {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: cancel) { Text(.commonCancel) }
                        .disabled(model.isSaving)
                        .accessibilityIdentifier("avatarDecoration.cancel")
                        .tint(.paeoniaTextPrimary)
                }
            }
        }
        .paeoniaBottomBar {
            Button {
                Task { await save() }
            } label: {
                Text(.avatarDecorationSave)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: model.isSaving))
            .disabled(model.isSaving || selection == model.decorations.own)
            .accessibilityLabel(Text(model.isSaving ? .settingsProfileSaving : .avatarDecorationSave))
            .accessibilityIdentifier("avatarDecoration.save")
            .padding(.vertical, PaeoniaSpacing.space16)
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth()
            // Pushed on the You tab, Save sits above the tab bar, and the choices
            // would show between the two.
            .onboardingBottomBarFade()
        }
        .interactiveDismissDisabled(model.isSaving)
    }

    /// Also true during a save, so the person cannot leave before it reports back.
    private var holdsUnsavedChoice: Bool {
        selection != model.decorations.own || model.isSaving
    }

    private func cancel() {
        if isSheet {
            dismiss()
        } else {
            choose(model.decorations.own)
        }
    }

    private func choose(_ decoration: AvatarDecoration) {
        withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange) {
            selection = decoration
        }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    private func choice(_ decoration: AvatarDecoration) -> some View {
        let selected = selection == decoration
        return Button {
            guard !selected else { return }
            PaeoniaHaptics.selection()
            choose(decoration)
        } label: {
            VStack(spacing: PaeoniaSpacing.space8) {
                PaeoniaDecoratedAvatar(
                    mediaAssetID: photoAssetID, name: name, tint: .paeoniaMe,
                    size: 64, decoration: decoration
                )
                .padding(64 * AvatarDecoration.maximumOutset)
                .overlay(alignment: .bottomTrailing) {
                    if selected { selectionMark }
                }
                .accessibilityHidden(true)

                Text(decoration.title)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(selected ? .paeoniaAccentPrimary : .paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space12)
            .background(
                selected ? Color.paeoniaAccentWell : Color.clear,
                in: .rect(cornerRadius: PaeoniaRadius.radius24, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .disabled(model.isSaving)
        .accessibilityLabel(Text(decoration.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("avatarDecoration.choice.\(decoration.rawValue)")
    }

    private var selectionMark: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.title3.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.paeoniaAccentPrimary, .paeoniaBackgroundPrimary)
            .background(Color.paeoniaBackgroundPrimary, in: .circle)
            .accessibilityHidden(true)
            .transition(reduceMotion ? .opacity : .paeoniaPop)
    }

    private func save() async {
        do {
            try await model.save(selection)
            banners.dismiss(for: .avatarDecoration)
            PaeoniaHaptics.profilePhotoSet()
            dismiss()
        } catch {
            let failure = PaeoniaFailure(error)
            banners.show(.error(
                title: String(localized: .avatarDecorationSaveFailed),
                message: String(localized: failure == .offline
                    ? .avatarDecorationSaveOffline : .avatarDecorationSaveOther),
                timing: .forFailure(failure)
            ), for: .avatarDecoration)
        }
    }
}
