import SwiftUI

/// The admin area, pushed from the You tab. Nothing else links here, and the server
/// checks admin access again on every call.
package struct AdminHubView: View {
    package let gateway: any AdminGateway

    package init(gateway: any AdminGateway) {
        self.gateway = gateway
    }

    package var body: some View {
        List {
            Group {
                casesSection
                peopleSection
                logSection
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .listStyle(.insetGrouped)
        .paeoniaGroupedList()
        .navigationTitle(Text(.adminHubTitle))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var casesSection: some View {
        Section {
            NavigationLink {
                AdminOpenCasesView(gateway: gateway)
            } label: {
                Label {
                    Text(.adminHubOpenCases)
                } icon: {
                    Image(systemName: "exclamationmark.bubble.fill")
                }
            }
        } header: {
            Text(.adminHubCasesSection)
        }
    }

    private var peopleSection: some View {
        Section {
            NavigationLink {
                AdminUsersView(bannedOnly: false, gateway: gateway)
            } label: {
                Label {
                    Text(.adminHubUsers)
                } icon: {
                    Image(systemName: "person.2.fill")
                }
            }

            NavigationLink {
                AdminUsersView(bannedOnly: true, gateway: gateway)
            } label: {
                Label {
                    Text(.adminHubBannedUsers)
                } icon: {
                    Image(systemName: "nosign")
                }
            }
        } header: {
            Text(.adminHubPeopleSection)
        }
    }

    private var logSection: some View {
        Section {
            NavigationLink {
                AdminAuditLogView(gateway: gateway)
            } label: {
                Label {
                    Text(.adminHubAuditLog)
                } icon: {
                    Image(systemName: "list.bullet.rectangle")
                }
            }
        } header: {
            Text(.adminHubLogSection)
        }
    }
}

/// The lists share the same first load, retry and empty states. Keep ordinary
/// pull-to-refresh gestures on the list, adding a scroll only for oversized copy.
struct AdminListOverlay: View {
    package let hasLoaded: Bool
    package let failure: PaeoniaFailure?
    package let isEmpty: Bool
    package let title: LocalizedStringResource
    package let message: LocalizedStringResource
    package let systemImage: String
    package let retry: () async -> Void

    @State private var isRetrying = false

    package var body: some View {
        if !hasLoaded, let failure {
            notice {
                PaeoniaLoadFailureView(failure: failure, offlineMessage: .commonLoadOfflineMessage) {
                    Button {
                        isRetrying = true
                        Task {
                            await retry()
                            isRetrying = false
                        }
                    } label: {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: isRetrying))
                    .disabled(isRetrying)
                }
            }
        } else if !hasLoaded {
            PaeoniaLoadingState {
                ProgressView().tint(.paeoniaAccentPrimary)
            }
        } else if isEmpty {
            notice {
                PaeoniaEmptyStateView(title: title, message: message, systemImage: systemImage)
            }
        }
    }

    private func notice(@ViewBuilder content: () -> some View) -> some View {
        ViewThatFits(in: .vertical) {
            content()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, PaeoniaSpacing.space20)
            PaeoniaScreenScroll { content() }
                .scrollDismissesKeyboard(.interactively)
        }
        .contentMargins(for: .container, edges: .horizontal)
    }
}
