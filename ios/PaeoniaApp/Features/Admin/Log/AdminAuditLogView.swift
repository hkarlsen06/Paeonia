import SwiftUI

/// The newest bans and unbans, with who did them and why.
struct AdminAuditLogView: View {
    @State private var viewModel: AdminAuditLogViewModel
    @Environment(\.noticeHost) private var notices

    @MainActor
    package init(gateway: any AdminGateway) {
        _viewModel = State(initialValue: AdminAuditLogViewModel(gateway: gateway))
    }

    package var body: some View {
        List {
            Section {
                ForEach(viewModel.entries) { entry in
                    AdminAuditRow(entry: entry)
                }
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .listStyle(.insetGrouped)
        .paeoniaGroupedList()
        .overlay {
            AdminListOverlay(
                hasLoaded: viewModel.hasLoaded,
                failure: viewModel.loadFailure,
                isEmpty: viewModel.entries.isEmpty,
                title: .adminAuditEmptyTitle,
                message: .adminAuditEmptyMessage,
                systemImage: "list.bullet.rectangle",
                retry: viewModel.load
            )
        }
        .navigationTitle(Text(.adminAuditTitle))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.load()
        }
        .refreshable {
            await viewModel.load()
        }
        .onChange(of: viewModel.notice) { _, notice in
            guard let notice else {
                return
            }
            notices?.show(notice.message)
            viewModel.dismissNotice()
        }
    }
}
