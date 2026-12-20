import MapKit
import SwiftUI

/// Inputs come only from the person searching. Never seed these from a round or photo.
struct GuessMySpotPlacePicker: View {
    let select: (GuessMySpotCoordinate) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var results: [MKMapItem] = []
    @State private var isSearching = false
    @State private var searchMessage: LocalizedStringResource?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    searchSection
                    coordinateSection
                }
                .listRowBackground(Color.paeoniaSurfacePrimary)
            }
            .paeoniaGroupedList()
            .navigationTitle(Text(.guessMySpotChoosePlace))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { dismiss() }
                }
            }
        }
    }

    private var searchSection: some View {
        Section {
            TextField(paeoniaPrompt: .guessMySpotPlaceSearch, text: $query)
                .onSubmit { Task { await search() } }
                .accessibilityIdentifier("guessMySpot.place.query")
            Button {
                Task { await search() }
            } label: {
                Text(.guessMySpotPlaceSearch)
                    .modifier(PaeoniaButtonLoadingModifier(isLoading: isSearching, spinnerColor: .paeoniaAccentPrimary))
            }
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            if let searchMessage { Text(searchMessage) }
            ForEach(results.indices, id: \.self) { index in
                let item = results[index]
                Button {
                    choose(GuessMySpotCoordinate(item.location.coordinate))
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.name ?? "")
                        Text(item.location.coordinate.latitude.formatted() + ", "
                            + item.location.coordinate.longitude.formatted())
                            .font(.caption)
                    }
                }
                .disabled(isSearching)
            }
        }
    }

    private var coordinateSection: some View {
        Section {
            TextField(paeoniaPrompt: .guessMySpotLatitude, text: $latitude)
                .keyboardType(.numbersAndPunctuation)
                .accessibilityIdentifier("guessMySpot.place.latitude")
            TextField(paeoniaPrompt: .guessMySpotLongitude, text: $longitude)
                .keyboardType(.numbersAndPunctuation)
                .accessibilityIdentifier("guessMySpot.place.longitude")
            Button(.guessMySpotChoosePlace) {
                if let coordinate { choose(coordinate) }
            }
            .disabled(coordinate == nil)
            .accessibilityIdentifier("guessMySpot.place.select")
        } footer: {
            Text(.guessMySpotCoordinateHelp)
        }
    }

    private var coordinate: GuessMySpotCoordinate? {
        GuessMySpotCoordinateInput.parse(latitude: latitude, longitude: longitude)
    }

    private func choose(_ coordinate: GuessMySpotCoordinate) {
        guard GuessMySpotRules.isValid(coordinate) else { return }
        select(coordinate)
        dismiss()
    }

    private func search() async {
        guard !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        // Keep the last rows in place while the search runs. A separate spinner row
        // would move the coordinate fields twice, even for a single result.
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let matches: [MKMapItem]
        let message: LocalizedStringResource?
        do {
            matches = try await MKLocalSearch(request: request).start().mapItems
            message = matches.isEmpty ? .guessMySpotPlaceSearchFailed : nil
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            matches = []
            message = PaeoniaFailure(error) == .offline
                ? .guessMySpotPlaceSearchOffline : .guessMySpotPlaceSearchUnavailable
        }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
            results = matches
            searchMessage = message
        }
    }
}

nonisolated enum GuessMySpotCoordinateInput {
    static func parse(latitude: String, longitude: String) -> GuessMySpotCoordinate? {
        func number(_ text: String) -> Double? {
            Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        guard let latitude = number(latitude), let longitude = number(longitude) else { return nil }
        let coordinate = GuessMySpotCoordinate(latitude: latitude, longitude: longitude)
        return GuessMySpotRules.isValid(coordinate) ? coordinate : nil
    }
}
