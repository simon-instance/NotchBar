import SwiftUI

/// The Rain tab: a place search with suggestions, a radar map, and the next 24 hours of rain.
struct RainForecastPanel: View {
    @ObservedObject var vm: NotchViewModel
    @ObservedObject var store: RainForecastStore
    @ObservedObject var search: LocationSearch
    @FocusState private var fieldFocused: Bool
    @State private var highlighted = 0
    @State private var scrubbed: Date?

    init(vm: NotchViewModel, store: RainForecastStore) {
        _vm = ObservedObject(wrappedValue: vm)
        _store = ObservedObject(wrappedValue: store)
        _search = ObservedObject(wrappedValue: store.search)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                searchField.frame(width: 300)
                status.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: 28)
            .zIndex(1)

            map.frame(height: 166)
            RainChart(forecast: store.forecast, scrubbed: $scrubbed).frame(height: 88)
        }
        // The suggestions hang over the map, under the search field.
        .overlay(alignment: .topLeading) {
            if vm.wantsKeyboard && !search.suggestions.isEmpty { suggestionList.offset(y: 32) }
        }
        .frame(height: 298, alignment: .top)
        .onChange(of: vm.wantsKeyboard) { _, typing in
            if !typing {
                fieldFocused = false
                search.clear()
            }
        }
        .onChange(of: search.suggestions) { _, _ in highlighted = 0 }
        .onChange(of: scrubbed) { _, date in
            if let date, !store.hasRadar(at: date) { store.prepareRainGrid() }
        }
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            ZStack(alignment: .leading) {
                TextField("", text: $search.query, prompt: Text(store.location.name).foregroundColor(.white.opacity(0.75)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .focused($fieldFocused)
                    .onSubmit(submit)
                    .onKeyPress(.escape) { vm.endTyping(); return .handled }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                // The notch never takes the keyboard on its own, so the first click asks for it.
                if !vm.wantsKeyboard {
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: startTyping)
                }
            }
            if store.isLoading {
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            } else if !search.query.isEmpty {
                Button { search.clear() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
            }
            Button(action: store.useCurrentLocation) {
                Image(systemName: store.followsCurrentLocation ? "location.fill" : "location")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(store.followsCurrentLocation ? Color.linkBlue : .white.opacity(0.6))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .help("Use Current Location")
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color(white: 0.11)))
        .overlay(Capsule().strokeBorder(.white.opacity(fieldFocused ? 0.22 : 0.08)))
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(search.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button { choose(suggestion) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mappin.circle.fill").font(.system(size: 11)).foregroundStyle(Color.linkBlue)
                        Text(suggestion.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(index == highlighted ? 0.12 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { highlighted = index } }
            }
        }
        .padding(4)
        .frame(width: 300)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color(white: 0.09)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        .transition(.opacity)
    }

    private func startTyping() {
        vm.beginTyping()
        // The window becomes key on the next pass of the run loop.
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func move(_ step: Int) {
        guard !search.suggestions.isEmpty else { return }
        highlighted = (highlighted + step + search.suggestions.count) % search.suggestions.count
    }

    private func submit() {
        if search.suggestions.indices.contains(highlighted) {
            choose(search.suggestions[highlighted])
            return
        }
        let text = search.query
        Task {
            guard let place = await search.resolve(text: text) else {
                vm.showToast("Couldn't find \(text).")
                return
            }
            store.select(place)
            vm.endTyping()
        }
    }

    private func choose(_ suggestion: LocationSearch.Suggestion) {
        Task {
            guard let place = await search.resolve(suggestion) else {
                vm.showToast("Couldn't find \(suggestion.title).")
                return
            }
            store.select(place)
            vm.endTyping()
        }
    }

    // MARK: Status

    private var status: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .trailing, spacing: 1) {
                Text(store.failure ?? statusText(now: context.date))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(store.failure == nil ? .white : Color.timerOrange)
                    .lineLimit(1)
                Text(sourceLine)
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
            }
        }
    }

    /// The summary for now, or the exact amount at the time the bar was dragged to.
    private func statusText(now: Date) -> String {
        guard let forecast = store.forecast else { return "Loading…" }
        guard let scrubbed, let sample = forecast.sample(at: scrubbed) else { return forecast.summary(now: now) }
        let amount = "\(forecast.hour(scrubbed))  \(String(format: "%.2f", sample.mmPerHour)) mm/h"
        guard store.hasRadar(at: scrubbed), let frame = store.radar(at: scrubbed) else { return "\(amount)  ·  model" }
        return "\(amount)  ·  radar \(forecast.hour(frame.frameTime))"
    }

    private var sourceLine: String {
        var parts: [String] = []
        if let forecast = store.forecast { parts.append("Forecast \(forecast.source.rawValue), updated \(forecast.hour(forecast.fetched))") }
        if let radar = store.radar { parts.append("Radar \(radar.attribution)") }
        return parts.joined(separator: " · ")
    }

    // MARK: Map

    @ViewBuilder private var map: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Group {
            if Snapshotter.isRendering {
                // ImageRenderer leaves out AppKit views, so stills show a stand-in.
                ZStack {
                    Color(red: 0.1, green: 0.12, blue: 0.15)
                    Image(systemName: "drop.circle.fill").font(.system(size: 26)).foregroundStyle(.blue)
                }
            } else {
                mapView
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08)))
        .overlay(alignment: .bottomTrailing) { attribution }
    }

    /// Radar while the bar is where radar exists, model rain once it goes past that. The
    /// nearest radar frame stays up until the model rain has loaded.
    private var mapView: some View {
        let beyondRadar = scrubbed.map { !store.hasRadar(at: $0) } ?? false
        let model = beyondRadar ? scrubbed.flatMap(store.modelFrame(at:)) : nil
        return RainMapView(location: store.location, radar: model == nil ? store.radar(at: scrubbed) : nil, modelRain: model)
    }

    /// RainViewer and Buienradar ask for a visible credit with a link.
    @ViewBuilder private var attribution: some View {
        HStack(spacing: 6) {
            if let radar = store.radar?.attribution, let link = Self.radarLink(radar) {
                Link("Radar © \(radar)", destination: link)
            }
            if store.forecast?.source == .buienradar, let url = URL(string: "https://www.buienradar.nl") {
                Link("Buienradar.nl", destination: url)
            }
        }
        .font(.system(size: 9, weight: .medium))
        .foregroundStyle(.white.opacity(0.7))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(.black.opacity(0.55)))
        .padding(6)
    }

    private static func radarLink(_ attribution: String) -> URL? {
        switch attribution {
        case "RainViewer": return URL(string: "https://www.rainviewer.com")
        case "OpenWeatherMap": return URL(string: "https://openweathermap.org")
        default: return nil
        }
    }
}
