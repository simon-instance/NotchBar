import Foundation

/// Fetches the next 24 hours of rain and the latest radar frame. Both are free and keyless.
///
/// The forecast comes from Open-Meteo. When that fails and the place is in or near the
/// Netherlands, Buienradar's 24-hour graph is tried instead.
enum RainForecastService {
    enum Failure: LocalizedError {
        case badResponse, noData
        var errorDescription: String? {
            switch self {
            case .badResponse: return "The forecast service didn't answer."
            case .noData: return "No forecast for this place."
            }
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func forecast(for location: RainLocation, now: Date = Date()) async throws -> PrecipitationForecast {
        do {
            return try await openMeteo(location, now: now)
        } catch {
            if error is CancellationError || !buienradarCovers(location) { throw error }
            return try await buienradar(location, now: now)
        }
    }

    // MARK: Open-Meteo

    /// Hourly `precipitation` is the sum of the hour *before* each time, in mm, which is
    /// the average mm/h of that hour. Each value is moved to the start of its hour.
    private static func openMeteo(_ location: RainLocation, now: Date) async throws -> PrecipitationForecast {
        var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        url.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", location.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", location.longitude)),
            .init(name: "hourly", value: "precipitation"),
            .init(name: "timezone", value: "auto"),
            .init(name: "timeformat", value: "unixtime"),
            // From the current hour, which holds the hour already gone, plus a spare.
            .init(name: "forecast_hours", value: "26"),
        ]
        struct Response: Decodable {
            struct Hourly: Decodable { let time: [Double]; let precipitation: [Double?] }
            let utc_offset_seconds: Int?
            let hourly: Hourly
        }
        let data = try await get(url.url!)
        let response = try JSONDecoder().decode(Response.self, from: data)
        let samples = zip(response.hourly.time, response.hourly.precipitation)
            .map { time, mm in PrecipitationSample(start: Date(timeIntervalSince1970: time - 3600), mmPerHour: max(0, mm ?? 0)) }
            .filter { $0.end > now }
            .prefix(24)
        guard samples.count >= 12 else { throw Failure.noData }
        let zone = response.utc_offset_seconds.flatMap(TimeZone.init(secondsFromGMT:)) ?? .current
        return PrecipitationForecast(samples: Array(samples), source: .openMeteo, timeZone: zone, fetched: now)
    }

    /// The next 24 hours of rain on a 7 by 7 grid around the place, in one Open-Meteo request.
    static func rainGrid(around location: RainLocation, now: Date = Date()) async throws -> RainGrid {
        let points = RainGrid.points(around: location)
        var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        url.queryItems = [
            .init(name: "latitude", value: points.map { String(format: "%.3f", $0.latitude) }.joined(separator: ",")),
            .init(name: "longitude", value: points.map { String(format: "%.3f", $0.longitude) }.joined(separator: ",")),
            .init(name: "hourly", value: "precipitation"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "forecast_hours", value: "26"),
        ]
        struct Response: Decodable {
            struct Hourly: Decodable { let time: [Double]; let precipitation: [Double?] }
            let hourly: Hourly
        }
        let responses = try JSONDecoder().decode([Response].self, from: try await get(url.url!))
        guard responses.count == points.count, let times = responses.first?.hourly.time else { throw Failure.noData }
        // The same hour shift as the chart: each value is the hour before its time.
        let hours = times.indices.filter { Date(timeIntervalSince1970: times[$0]).timeIntervalSince(now) > 0 }.prefix(24)
        guard hours.count >= 12, responses.allSatisfy({ $0.hourly.precipitation.count == times.count }) else { throw Failure.noData }
        let starts = hours.map { Date(timeIntervalSince1970: times[$0] - 3600) }
        let values = hours.map { hour in responses.map { max(0, $0.hourly.precipitation[hour] ?? 0) } }
        return RainGrid(location: location, starts: starts, values: values, fetched: now)
    }

    // MARK: Buienradar

    /// Buienradar covers the Netherlands, Belgium and a margin around them.
    static func buienradarCovers(_ location: RainLocation) -> Bool {
        (49.5...54.0).contains(location.latitude) && (2.0...8.0).contains(location.longitude)
    }

    /// Each entry is an intensity in mm/h at a moment. The entries are averaged per hour so
    /// the chart has the same shape whatever step Buienradar uses.
    private static func buienradar(_ location: RainLocation, now: Date) async throws -> PrecipitationForecast {
        var url = URLComponents(string: "https://graphdata.buienradar.nl/3.0/forecast/geo/Rain24Hour")!
        url.queryItems = [
            .init(name: "lat", value: String(format: "%.2f", location.latitude)),
            .init(name: "lon", value: String(format: "%.2f", location.longitude)),
        ]
        struct Response: Decodable {
            struct Entry: Decodable { let datetime: String?; let utcdatetime: String?; let precipitation: Double? }
            let forecasts: [Entry]
        }
        let data = try await get(url.url!)
        let entries = try JSONDecoder().decode(Response.self, from: data).forecasts
        let amsterdam = TimeZone(identifier: "Europe/Amsterdam") ?? .current
        let points: [(Date, Double)] = entries.compactMap { entry in
            guard let mm = entry.precipitation else { return nil }
            if let utc = entry.utcdatetime, let date = parse(utc, zone: TimeZone(identifier: "UTC")!) { return (date, max(0, mm)) }
            if let local = entry.datetime, let date = parse(local, zone: amsterdam) { return (date, max(0, mm)) }
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = amsterdam
        guard let first = calendar.dateInterval(of: .hour, for: now)?.start else { throw Failure.noData }
        let samples: [PrecipitationSample] = (0..<24).compactMap { hour in
            let start = first.addingTimeInterval(Double(hour) * 3600)
            let inHour = points.filter { $0.0 >= start && $0.0 < start.addingTimeInterval(3600) }.map { $0.1 }
            guard !inHour.isEmpty else { return nil }
            return PrecipitationSample(start: start, mmPerHour: inHour.reduce(0, +) / Double(inHour.count))
        }
        guard samples.count >= 12 else { throw Failure.noData }
        return PrecipitationForecast(samples: samples, source: .buienradar, timeZone: amsterdam, fetched: now)
    }

    private static func parse(_ text: String, zone: TimeZone) -> Date? {
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            f.dateFormat = format
            if let date = f.date(from: text) { return date }
        }
        return nil
    }

    // MARK: Radar

    /// Where an OpenWeatherMap key can be set instead of using RainViewer:
    /// `defaults write com.local.notchbar rainRadarOpenWeatherMapKey <key>`.
    static let openWeatherMapKeyDefault = "rainRadarOpenWeatherMapKey"

    private static var openWeatherMapKey: String? {
        let key = UserDefaults.standard.string(forKey: openWeatherMapKeyDefault)
            ?? ProcessInfo.processInfo.environment["NOTCHBAR_OWM_KEY"]
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        return key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
    }

    /// Every radar frame, oldest first: RainViewer's past frames (about two hours) and any
    /// nowcast frames after them. RainViewer's free tier is keyless, up to zoom 7; NotchBar
    /// enlarges zoom 7 tiles for closer views. An OpenWeatherMap key gives one live frame.
    static func radarFrames(now: Date = Date()) async throws -> [RadarLayer] {
        if let key = openWeatherMapKey {
            return [RadarLayer(template: "https://tile.openweathermap.org/map/precipitation_new/{z}/{x}/{y}.png?appid=\(key)",
                               nativeMaxZ: nil, attribution: "OpenWeatherMap", frameTime: now)]
        }
        struct Maps: Decodable {
            struct Frame: Decodable { let time: Double; let path: String }
            struct Radar: Decodable { let past: [Frame]; let nowcast: [Frame]? }
            let host: String
            let radar: Radar
        }
        let data = try await get(URL(string: "https://api.rainviewer.com/public/weather-maps.json")!)
        let maps = try JSONDecoder().decode(Maps.self, from: data)
        let frames = (maps.radar.past + (maps.radar.nowcast ?? [])).sorted { $0.time < $1.time }
        guard !frames.isEmpty else { throw Failure.noData }
        // 256 px tiles, colour scheme 2 (Universal Blue), smoothed, no separate snow colours.
        return frames.map {
            RadarLayer(template: "\(maps.host)\($0.path)/256/{z}/{x}/{y}/2/1_0.png",
                       nativeMaxZ: 7, attribution: "RainViewer", frameTime: Date(timeIntervalSince1970: $0.time))
        }
    }

    private static func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.badResponse }
        return data
    }
}
