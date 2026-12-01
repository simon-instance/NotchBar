import CoreLocation
import Foundation

/// A place to forecast, shown as "City, Country".
struct RainLocation: Codable, Equatable {
    var name: String
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    static let fallback = RainLocation(name: "Amsterdam, Netherlands", latitude: 52.8126, longitude: 5.8372)

    /// "Amsterdam" and "North-Holland, Netherlands" become "Amsterdam, Netherlands".
    static func displayName(city: String?, country: String?) -> String? {
        let parts = [city, country].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.count == 2 && parts[0] == parts[1] ? parts[0] : parts.joined(separator: ", ")
    }
}

/// One hour of the forecast. `mmPerHour` is the rain that falls during that hour.
struct PrecipitationSample: Equatable, Identifiable {
    let start: Date
    let mmPerHour: Double
    var id: Date { start }
    var end: Date { start.addingTimeInterval(3600) }
}

/// The next 24 hours of rain for one place, starting at the hour that holds now.
struct PrecipitationForecast: Equatable {
    enum Source: String { case openMeteo = "Open-Meteo", buienradar = "Buienradar" }

    let samples: [PrecipitationSample]
    let source: Source
    /// The forecast place's time zone, so the hour labels read as local time there.
    let timeZone: TimeZone
    let fetched: Date

    var start: Date { samples.first?.start ?? fetched }
    var end: Date { samples.last?.end ?? fetched.addingTimeInterval(24 * 3600) }
    var peak: Double { samples.map(\.mmPerHour).max() ?? 0 }

    /// Below this, a sample counts as dry. Models report traces of 0.01 to 0.05 mm.
    static let wetThreshold = 0.1

    func sample(at date: Date) -> PrecipitationSample? {
        samples.first { $0.start <= date && date < $0.end }
    }

    /// "Dry for the next 24 hours", "Rain now, 1.2 mm/h", or "Rain from 15:00".
    func summary(now: Date) -> String {
        if let current = sample(at: now), current.mmPerHour >= Self.wetThreshold {
            if let dry = samples.first(where: { $0.start > now && $0.mmPerHour < Self.wetThreshold }) {
                return "Rain now, \(Self.format(current.mmPerHour)) mm/h, until \(hour(dry.start))"
            }
            return "Rain now, \(Self.format(current.mmPerHour)) mm/h"
        }
        if let next = samples.first(where: { $0.end > now && $0.mmPerHour >= Self.wetThreshold }) {
            return "Rain from \(hour(next.start)), up to \(Self.format(peak)) mm/h"
        }
        return "Dry for the next 24 hours"
    }

    func hour(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    static func format(_ mm: Double) -> String {
        mm >= 10 ? String(format: "%.0f", mm) : String(format: "%.1f", mm)
    }
}

/// A radar tile source in `{z}/{x}/{y}` form.
struct RadarLayer: Equatable {
    let template: String
    /// The highest zoom the provider serves. Closer zooms enlarge its tiles.
    let nativeMaxZ: Int?
    let attribution: String
    let frameTime: Date
}
