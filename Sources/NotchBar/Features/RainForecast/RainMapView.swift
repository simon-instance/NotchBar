import MapKit
import SwiftUI

/// A dark MapKit map centred on the place, with a blue droplet pin and the radar on top.
///
/// The radar sits above the roads and below the labels, so borders, coastlines and place
/// names stay readable through it. The map only exists while the Rain tab is on screen.
struct RainMapView: NSViewRepresentable {
    let location: RainLocation
    let radar: RadarLayer?
    /// Model rain for an hour beyond the radar. It takes the radar's place on the map.
    var modelRain: RainGridFrame?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.appearance = NSAppearance(named: .darkAqua)
        map.mapType = .mutedStandard
        map.pointOfInterestFilter = .excludingAll
        map.showsCompass = false
        map.showsZoomControls = false
        map.showsScale = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        // The radar is too coarse to be useful closer than a town, or wider than a region.
        map.cameraZoomRange = MKMapView.CameraZoomRange(minCenterCoordinateDistance: 12_000, maxCenterCoordinateDistance: 4_000_000)
        context.coordinator.place(location, on: map, animated: false)
        context.coordinator.show(radar, on: map)
        context.coordinator.show(modelRain, on: map)
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        context.coordinator.place(location, on: map, animated: true)
        context.coordinator.show(radar, on: map)
        context.coordinator.show(modelRain, on: map)
    }

    static func dismantleNSView(_ map: MKMapView, coordinator: Coordinator) {
        map.removeOverlays(map.overlays)
        map.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        private let pin = MKPointAnnotation()
        private var shownLocation: RainLocation?
        private var overlay: RainTileOverlay?
        private var modelOverlay: RainGridOverlay?

        func place(_ location: RainLocation, on map: MKMapView, animated: Bool) {
            guard location != shownLocation else { return }
            shownLocation = location
            pin.coordinate = location.coordinate
            pin.title = location.name
            if !map.annotations.contains(where: { $0 === pin }) { map.addAnnotation(pin) }
            // About 130 km top to bottom: the town, and the showers heading for it.
            let region = MKCoordinateRegion(center: location.coordinate,
                                            span: MKCoordinateSpan(latitudeDelta: 1.2, longitudeDelta: 1.2))
            map.setRegion(map.regionThatFits(region), animated: animated)
        }

        func show(_ radar: RadarLayer?, on map: MKMapView) {
            guard radar != overlay?.layer else { return }
            let old = overlay
            overlay = nil
            if let radar {
                let new = RainTileOverlay(layer: radar)
                map.addOverlay(new, level: .aboveRoads)
                overlay = new
            }
            // The new frame goes on before the old one comes off, so the radar doesn't blink.
            if let old { map.removeOverlay(old) }
        }

        func show(_ frame: RainGridFrame?, on map: MKMapView) {
            guard frame != modelOverlay?.frame else { return }
            let old = modelOverlay
            modelOverlay = nil
            if let frame {
                let new = RainGridOverlay(frame: frame)
                map.addOverlay(new, level: .aboveRoads)
                modelOverlay = new
            }
            if let old { map.removeOverlay(old) }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay is RainGridOverlay { return RainGridRenderer(overlay: overlay) }
            guard let tiles = overlay as? MKTileOverlay else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKTileOverlayRenderer(tileOverlay: tiles)
            renderer.alpha = 0.7
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation === pin else { return nil }
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: "rain-pin") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "rain-pin")
            view.annotation = annotation
            view.markerTintColor = .systemBlue
            view.glyphImage = NSImage(systemSymbolName: "drop.fill", accessibilityDescription: "Selected place")
            view.titleVisibility = .hidden
            view.displayPriority = .required
            return view
        }
    }
}
