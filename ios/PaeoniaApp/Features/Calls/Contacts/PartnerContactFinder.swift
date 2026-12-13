import SwiftUI

/// Finds the contact the person has for the partner, by name, so Paeonia can add its rows to it.
/// It needs full access to Contacts, because iOS lets an app with limited access change only the
/// contacts it made: a shared contact failed to save as "Record is read-only" on the developer's
/// iPhone on 2026-11-22.
struct PartnerContactFinder: View {
    let partnerName: String
    let onPick: (String) -> Void
    let onCancel: () -> Void

    @State private var query: String
    @State private var matches: [PartnerContactCard.Match] = []

    init(partnerName: String, onPick: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.partnerName = partnerName
        self.onPick = onPick
        self.onCancel = onCancel
        _query = State(initialValue: partnerName)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(matches) { match in
                        Button(match.name) { onPick(match.id) }
                            .foregroundStyle(.paeoniaTextPrimary)
                    }
                } footer: {
                    Text(.callsContactFinderFooter(partnerName))
                }
                .listRowBackground(Color.paeoniaSurfacePrimary)
            }
            .paeoniaGroupedList()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(Text(.callsContactFinderTitle(partnerName)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onCancel) { Text(.commonCancel) }
                        .tint(.paeoniaTextPrimary)
                }
            }
            .task(id: query) {
                matches = await PartnerContactCard.visibleCards(named: query)
            }
        }
        .preferredColorScheme(.dark)
    }
}
