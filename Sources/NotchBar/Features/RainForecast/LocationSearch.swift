import MapKit

/// Live "City, Country" suggestions as you type, from MapKit's own search completer.
@MainActor
final class LocationSearch: NSObject, ObservableObject {
    struct Suggestion: Identifiable, Equatable {
        let id: String
        let title: String
        fileprivate let completion: MKLocalSearchCompletion?

        static func == (a: Suggestion, b: Suggestion) -> Bool { a.id == b.id }
    }

    @Published private(set) var suggestions: [Suggestion] = []
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            let text = query.trimmingCharacters(in: .whitespaces)
            if text.isEmpty {
                completer.cancel()
                suggestions = []
            } else {
                completer.queryFragment = text
            }
        }
    }

    private lazy var completer: MKLocalSearchCompleter = {
        let completer = MKLocalSearchCompleter()
        completer.resultTypes = .address
        completer.delegate = self
        return completer
    }()

    func clear() {
        query = ""
        suggestions = []
    }

    /// The coordinates and "City, Country" name for a suggestion.
    func resolve(_ suggestion: Suggestion) async -> RainLocation? {
        guard let completion = suggestion.completion else { return await resolve(text: suggestion.title) }
        let request = MKLocalSearch.Request(completion: completion)
        request.resultTypes = .address
        return await run(request, fallbackName: suggestion.title)
    }

    /// Resolves typed text, for pressing Return without picking a suggestion.
    func resolve(text: String) async -> RainLocation? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = .address
        return await run(request, fallbackName: text)
    }

    private func run(_ request: MKLocalSearch.Request, fallbackName: String) async -> RainLocation? {
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        let mark = item.placemark
        let name = RainLocation.displayName(city: mark.locality ?? item.name ?? mark.administrativeArea, country: mark.country)
        return RainLocation(name: name ?? fallbackName, latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude)
    }

    fileprivate func update(_ results: [MKLocalSearchCompletion]) {
        // Results for an older fragment can arrive after the field was cleared.
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { suggestions = []; return }
        var seen = Set<String>()
        suggestions = results.compactMap { result -> Suggestion? in
            let parts = (result.title + ", " + result.subtitle)
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            // Street addresses start with a number or contain one; places don't.
            guard let city = parts.first, !city.contains(where: \.isNumber) else { return nil }
            let title = RainLocation.displayName(city: city, country: parts.count > 1 ? parts.last : nil) ?? city
            guard seen.insert(title).inserted else { return nil }
            return Suggestion(id: title, title: title, completion: result)
        }
        .prefix(5)
        .map { $0 }
    }
}

extension LocationSearch: MKLocalSearchCompleterDelegate {
    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        MainActor.assumeIsolated { self.update(results) }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { self.update([]) }
    }
}
