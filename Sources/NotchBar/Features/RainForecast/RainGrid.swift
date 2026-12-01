import CoreGraphics
import Foundation
import MapKit

/// Forecast rain on a coarse grid around a place, one set of values per hour. Radar can't
/// look ahead, so the map paints this model data instead when the time is beyond the radar.
final class RainGrid {
    static let side = 7
    static let latitudeSpan = 3.0

    let location: RainLocation
    let starts: [Date]
    /// `values[hour][row * side + column]`, in mm/h. Row 0 is the north edge, column 0 the west.
    let values: [[Double]]
    let fetched: Date
    let latitudeRange: ClosedRange<Double>
    let longitudeRange: ClosedRange<Double>

    private let lock = NSLock()
    private var images: [Int: CGImage] = [:]

    init(location: RainLocation, starts: [Date], values: [[Double]], fetched: Date) {
        self.location = location
        self.starts = starts
        self.values = values
        self.fetched = fetched
        let (latitudes, longitudes) = Self.bounds(around: location)
        latitudeRange = latitudes
        longitudeRange = longitudes
    }

    static func bounds(around location: RainLocation) -> (ClosedRange<Double>, ClosedRange<Double>) {
        let lonSpan = min(latitudeSpan / max(cos(location.latitude * .pi / 180), 0.15), 20)
        return ((location.latitude - latitudeSpan / 2)...(location.latitude + latitudeSpan / 2),
                (location.longitude - lonSpan / 2)...(location.longitude + lonSpan / 2))
    }

    /// The grid points in the order the values use: north to south, west to east.
    static func points(around location: RainLocation) -> [(latitude: Double, longitude: Double)] {
        let (latitudes, longitudes) = bounds(around: location)
        let steps = Double(side - 1)
        return (0..<side).flatMap { row in
            (0..<side).map { column in
                (latitudes.upperBound - Double(row) / steps * (latitudes.upperBound - latitudes.lowerBound),
                 longitudes.lowerBound + Double(column) / steps * (longitudes.upperBound - longitudes.lowerBound))
            }
        }
    }

    var mapRect: MKMapRect {
        let northWest = MKMapPoint(CLLocationCoordinate2D(latitude: latitudeRange.upperBound, longitude: longitudeRange.lowerBound))
        let southEast = MKMapPoint(CLLocationCoordinate2D(latitude: latitudeRange.lowerBound, longitude: longitudeRange.upperBound))
        return MKMapRect(x: northWest.x, y: northWest.y, width: southEast.x - northWest.x, height: southEast.y - northWest.y)
    }

    func hourIndex(at date: Date) -> Int? {
        starts.lastIndex { $0 <= date }.flatMap { date < starts[$0].addingTimeInterval(3600) ? $0 : nil }
    }

    /// The rain of one hour as a smooth, semi-transparent picture of the grid's area.
    func image(hour: Int) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        if let cached = images[hour] { return cached }
        guard values.indices.contains(hour) else { return nil }
        let image = render(values[hour])
        images[hour] = image
        return image
    }

    private func render(_ cells: [Double]) -> CGImage? {
        let size = 192, last = Double(Self.side - 1)
        let rect = mapRect
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for j in 0..<size {
            for i in 0..<size {
                // Each pixel is placed on the map first, so the picture lines up with the
                // map's projection rather than with plain degrees.
                let point = MKMapPoint(x: rect.minX + (Double(i) + 0.5) / Double(size) * rect.width,
                                       y: rect.minY + (Double(j) + 0.5) / Double(size) * rect.height)
                let coordinate = point.coordinate
                let row = (latitudeRange.upperBound - coordinate.latitude) / (latitudeRange.upperBound - latitudeRange.lowerBound) * last
                let column = (coordinate.longitude - longitudeRange.lowerBound) / (longitudeRange.upperBound - longitudeRange.lowerBound) * last
                let mm = Self.sample(cells, row: min(max(row, 0), last), column: min(max(column, 0), last))
                let (r, g, b, a) = Self.color(mm)
                let offset = (j * size + i) * 4
                pixels[offset] = UInt8(r * a * 255)
                pixels[offset + 1] = UInt8(g * a * 255)
                pixels[offset + 2] = UInt8(b * a * 255)
                pixels[offset + 3] = UInt8(a * 255)
            }
        }
        return pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    private static func sample(_ cells: [Double], row: Double, column: Double) -> Double {
        let r0 = Int(row), c0 = Int(column)
        let r1 = min(r0 + 1, side - 1), c1 = min(c0 + 1, side - 1)
        let fr = row - Double(r0), fc = column - Double(c0)
        let top = cells[r0 * side + c0] * (1 - fc) + cells[r0 * side + c1] * fc
        let bottom = cells[r1 * side + c0] * (1 - fc) + cells[r1 * side + c1] * fc
        return top * (1 - fr) + bottom * fr
    }

    /// Light blue for drizzle, through blue and violet to red for a downpour.
    private static func color(_ mm: Double) -> (Double, Double, Double, Double) {
        let stops: [(mm: Double, rgba: (Double, Double, Double, Double))] = [
            (0.05, (0.45, 0.75, 1.0, 0.0)), (0.2, (0.45, 0.75, 1.0, 0.35)), (1, (0.2, 0.5, 1.0, 0.6)),
            (3, (0.15, 0.3, 0.9, 0.75)), (8, (0.7, 0.25, 0.9, 0.85)), (20, (1.0, 0.3, 0.3, 0.9)),
        ]
        guard mm > stops[0].mm else { return (0, 0, 0, 0) }
        for (low, high) in zip(stops, stops.dropFirst()) where mm <= high.mm {
            let t = (mm - low.mm) / (high.mm - low.mm)
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
            return (mix(low.rgba.0, high.rgba.0), mix(low.rgba.1, high.rgba.1), mix(low.rgba.2, high.rgba.2), mix(low.rgba.3, high.rgba.3))
        }
        return stops[stops.count - 1].rgba
    }
}

/// One hour of a `RainGrid`.
struct RainGridFrame: Equatable {
    let grid: RainGrid
    let hour: Int

    static func == (a: RainGridFrame, b: RainGridFrame) -> Bool { a.grid === b.grid && a.hour == b.hour }
}

/// The map overlay that holds one hour of a `RainGrid`.
final class RainGridOverlay: NSObject, MKOverlay {
    let frame: RainGridFrame
    let image: CGImage?
    let boundingMapRect: MKMapRect

    var coordinate: CLLocationCoordinate2D { frame.grid.location.coordinate }

    init(frame: RainGridFrame) {
        self.frame = frame
        // Drawn up front: MapKit asks the renderer to draw from background threads.
        image = frame.grid.image(hour: frame.hour)
        boundingMapRect = frame.grid.mapRect
    }
}

final class RainGridRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? RainGridOverlay, let image = overlay.image else { return }
        let rect = self.rect(for: overlay.boundingMapRect)
        context.interpolationQuality = .high
        // The map's drawing space runs downwards, which would turn the picture over.
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: rect)
    }
}
