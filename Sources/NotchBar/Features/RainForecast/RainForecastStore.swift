import CoreLocation
import Foundation

/// The Rain tab's state: the place, its next 24 hours of rain, and the radar frame.
///
/// Like Activity, it only works while its tab is on screen: it fetches when the tab opens
/// if the data is more than ten minutes old, then every ten minutes while it stays open.
/// Picking a place fetches at once. The chosen place is saved; until one is chosen it
/// uses your current location if Location Services allows it, or Amsterdam.
@MainActor
final class RainForecastStore: NSObject, ObservableObject {
    @Published private(set) var location: RainLocation
    @Published private(set) var forecast: PrecipitationForecast?
    @Published private(set) var radarFrames: [RadarLayer] = []
    @Published private(set) var rainGrid: RainGrid?
    @Published private(set) var isLoading = false
    @Published private(set) var failure: String?
    /// True while the place follows your current location rather than a saved choice.
    @Published private(set) var followsCurrentLocation: Bool

    let search = LocationSearch()

    private static let locationKey = "rainForecastLocation"
    private static let refreshInterval: TimeInterval = 600
    private var isActive = false
    private var lastFetch: Date?
    private var loadTask: Task<Void, Never>?
    private var gridTask: Task<Void, Never>?
    private lazy var refreshTimer = EfficientTimer(interval: Self.refreshInterval, tolerance: 180) { [weak self] in
        self?.refresh()
    }
    private lazy var locationManager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        return manager
    }()

    override init() {
        if let data = UserDefaults.standard.data(forKey: Self.locationKey),
           let saved = try? JSONDecoder().decode(RainLocation.self, from: data) {
            location = saved
            followsCurrentLocation = false
        } else {
            location = .fallback
            followsCurrentLocation = true
        }
        super.init()
    }

    /// Called as the tab appears and disappears.
    func setActive(_ active: Bool) {
        guard active != isActive, !Snapshotter.isRendering else { return }
        isActive = active
        guard active else {
            refreshTimer.stop()
            return
        }
        if followsCurrentLocation { requestCurrentLocation() }
        if lastFetch.map({ Date().timeIntervalSince($0) > Self.refreshInterval }) ?? true { refresh() }
        refreshTimer.start()
    }

    /// Saves a place and fetches its forecast and radar at once.
    func select(_ place: RainLocation) {
        followsCurrentLocation = false
        if let data = try? JSONEncoder().encode(place) { UserDefaults.standard.set(data, forKey: Self.locationKey) }
        move(to: place)
    }

    /// Forgets the saved place and follows where the Mac is.
    func useCurrentLocation() {
        UserDefaults.standard.removeObject(forKey: Self.locationKey)
        followsCurrentLocation = true
        requestCurrentLocation()
    }

    func refresh() {
        loadTask?.cancel()
        let place = location
        isLoading = true
        loadTask = Task { [weak self] in
            async let forecast = RainForecastService.forecast(for: place)
            async let radar = RainForecastService.radarFrames()
            let newForecast = try? await forecast
            let newFrames = try? await radar
            guard let self, !Task.isCancelled else { return }
            if let newForecast { self.forecast = newForecast }
            if let newFrames, newFrames != self.radarFrames { self.radarFrames = newFrames }
            self.failure = newForecast == nil ? "Couldn't load the forecast. It will try again in a few minutes." : nil
            if newForecast != nil { self.lastFetch = Date() }
            self.isLoading = false
        }
    }

    /// Whether a radar frame lies within a quarter of an hour of `date`.
    func hasRadar(at date: Date) -> Bool {
        radarFrames.contains { abs($0.frameTime.timeIntervalSince(date)) <= 900 }
    }

    /// The model rain for the hour holding `date`, once `prepareRainGrid()` has fetched it.
    func modelFrame(at date: Date) -> RainGridFrame? {
        guard let grid = rainGrid, grid.location == location, let hour = grid.hourIndex(at: date) else { return nil }
        return RainGridFrame(grid: grid, hour: hour)
    }

    /// Fetches the rain grid the first time the bar is dragged past the radar, and again
    /// when it is half an hour old.
    func prepareRainGrid() {
        guard !Snapshotter.isRendering, gridTask == nil else { return }
        if let grid = rainGrid, grid.location == location, Date().timeIntervalSince(grid.fetched) < 1800 { return }
        let place = location
        gridTask = Task { [weak self] in
            let grid = try? await RainForecastService.rainGrid(around: place)
            guard let self, !Task.isCancelled else { return }
            self.gridTask = nil
            if let grid, self.location == place { self.rainGrid = grid }
        }
    }

    /// The newest frame that is not ahead of now: what the map shows by default.
    var radar: RadarLayer? { radar(at: nil) }

    /// The frame closest to `date`, or the newest past frame when `date` is nil. A date beyond
    /// the frames the provider has gives its nearest frame.
    func radar(at date: Date?) -> RadarLayer? {
        guard let date else { return radarFrames.last { $0.frameTime <= Date() } ?? radarFrames.last }
        return radarFrames.min { abs($0.frameTime.timeIntervalSince(date)) < abs($1.frameTime.timeIntervalSince(date)) }
    }

    /// Sample data for snapshot rendering.
    func setPreview(_ forecast: PrecipitationForecast, location: RainLocation) {
        self.forecast = forecast
        self.location = location
        followsCurrentLocation = false
    }

    private func move(to place: RainLocation) {
        guard place != location || forecast == nil else { return }
        if place.name != location.name { forecast = nil }
        if place != location {
            gridTask?.cancel()
            gridTask = nil
            rainGrid = nil
        }
        location = place
        refresh()
    }

    private func requestCurrentLocation() {
        switch locationManager.authorizationStatus {
        case .notDetermined: locationManager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorized: locationManager.requestLocation()
        default:
            // Not allowed: stay on the default place.
            if location != .fallback && followsCurrentLocation { move(to: .fallback) }
        }
    }

    private func currentLocationFound(_ coordinate: CLLocationCoordinate2D) async {
        guard followsCurrentLocation else { return }
        let mark = try? await CLGeocoder()
            .reverseGeocodeLocation(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)).first
        let name = RainLocation.displayName(city: mark?.locality ?? mark?.administrativeArea, country: mark?.country)
            ?? String(format: "%.2f, %.2f", coordinate.latitude, coordinate.longitude)
        guard followsCurrentLocation else { return }
        // Rounded to about a kilometre, like the weather widget.
        move(to: RainLocation(name: name, latitude: (coordinate.latitude * 100).rounded() / 100,
                              longitude: (coordinate.longitude * 100).rounded() / 100))
    }
}

extension RainForecastStore: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.isActive, self.followsCurrentLocation else { return }
            self.requestCurrentLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        Task { @MainActor in await self.currentLocationFound(coordinate) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
