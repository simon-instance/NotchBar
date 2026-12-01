import Foundation
import ImageIO
import MapKit
import UniformTypeIdentifiers

/// Semi-transparent radar tiles drawn over the map, under its labels.
///
/// A missing tile (404, offline, bad image) loads as a transparent tile, so MapKit never
/// sees an error. Past the provider's highest zoom, the tile is cut out of its ancestor at
/// that zoom and enlarged, so the radar stays visible when zoomed in. One ancestor covers
/// many on-screen tiles, so it is fetched once and kept for the overlay's lifetime.
final class RainTileOverlay: MKTileOverlay {
    let layer: RadarLayer

    private let lock = NSLock()
    private var cache: [URL: Data] = [:]
    private var waiting: [URL: [(Data?) -> Void]] = [:]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 0)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    init(layer: RadarLayer) {
        self.layer = layer
        super.init(urlTemplate: nil)
        canReplaceMapContent = false
        tileSize = CGSize(width: 256, height: 256)
        minimumZ = 1
    }

    override func url(forTilePath path: MKTileOverlayPath) -> URL {
        let text = layer.template
            .replacingOccurrences(of: "{z}", with: String(path.z))
            .replacingOccurrences(of: "{x}", with: String(path.x))
            .replacingOccurrences(of: "{y}", with: String(path.y))
        return URL(string: text) ?? URL(fileURLWithPath: "/dev/null")
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let shift = layer.nativeMaxZ.map { max(0, path.z - $0) } ?? 0
        guard shift > 0 else {
            fetch(url(forTilePath: path)) { data in result(data ?? Self.emptyTile, nil) }
            return
        }
        // Beyond 8 levels a tile would come from less than one pixel.
        guard shift <= 8 else { result(Self.emptyTile, nil); return }
        var ancestor = path
        ancestor.z = path.z - shift
        ancestor.x = path.x >> shift
        ancestor.y = path.y >> shift
        let column = path.x - (ancestor.x << shift)
        let row = path.y - (ancestor.y << shift)
        fetch(url(forTilePath: ancestor)) { data in
            result(data.flatMap { Self.enlarge($0, shift: shift, column: column, row: row) } ?? Self.emptyTile, nil)
        }
    }

    /// Fetches each URL once, however many tiles ask for it at the same time.
    private func fetch(_ url: URL, completion: @escaping (Data?) -> Void) {
        lock.lock()
        if let data = cache[url] { lock.unlock(); completion(data); return }
        if waiting[url] != nil { waiting[url]?.append(completion); lock.unlock(); return }
        waiting[url] = [completion]
        lock.unlock()

        Self.session.dataTask(with: url) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200 && data?.isEmpty == false
            guard let self else { return }
            self.lock.lock()
            if ok, let data { self.cache[url] = data }
            let callbacks = self.waiting.removeValue(forKey: url) ?? []
            self.lock.unlock()
            callbacks.forEach { $0(ok ? data : nil) }
        }.resume()
    }

    /// Cuts one tile out of an ancestor `shift` levels up and scales it to 256 px.
    private static func enlarge(_ data: Data, shift: Int, column: Int, row: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let side = CGFloat(image.width) / CGFloat(1 << shift)
        // CGImage cropping counts from the top left, like tile rows.
        let rect = CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side).integral
        guard let piece = image.cropping(to: rect),
              let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(piece, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        return context.makeImage().flatMap(RainTileOverlay.png)
    }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// A fully transparent tile, for tiles that don't exist.
    static let emptyTile: Data = {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context?.makeImage().flatMap(RainTileOverlay.png) ?? Data()
    }()
}
