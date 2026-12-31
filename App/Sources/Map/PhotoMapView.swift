import LightCraftBridge
import MapKit
import SwiftUI

/// The photos of the current view on a map. Pins gather when they are close; a tap shows what is there.
struct PhotoMapView: View {
    /// Shows the photos chosen here in the grid; the view that opened this one leaves it.
    let showPhotos: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var placed: [PlacedPhoto]?
    @State private var chosen: [UInt64] = []
    @State private var map: MapModel?
    @State private var sheet: Sheet?
    @State private var filling = false
    @State private var asksToDownload = false
    @State private var outcome: String?
    @AppStorage("map.style") private var style = Style.standard

    enum Style: String, CaseIterable { case standard, satellite, hybrid }
    private enum Sheet: Identifiable { case places, track; var id: Self { self } }
    private nonisolated struct Answer: Decodable, Sendable { let photos: [PlacedPhoto] }
    private struct Shown: Equatable { let photos: Int; let history: EditHistory; let mapped: UInt64? }

    var body: some View {
        ClusterMap(photos: placed ?? [], places: map?.places.locations ?? [], lines: map?.lines ?? [], style: style, map: map, engine: library.engine, router: router) { chosen = $0 }
            .ignoresSafeArea(edges: .bottom)
            .overlay {
                if placed?.isEmpty == true, map?.places.locations.isEmpty != false, map?.lines.isEmpty != false {
                    ContentUnavailableView("No Places", systemImage: "mappin.slash", description: Text("None of these photos knows where it was taken. You can choose a place in Info, or take the places from a GPS track."))
                        .background(.background)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if filling { ProgressView("Filling in place names…").padding().glassEffect().padding() } else if !chosen.isEmpty { strip }
            }
            .navigationTitle("Map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            // (the map itself comes from Apple; it is told the region on screen, never the photos)
            .task(id: Shown(photos: library.photos.count, history: library.history, mapped: router.mapped)) {
                // (at once: this can start again while it waits, and a second model would lose what the first was told)
                let model = map ?? MapModel(library: library)
                map = model
                let photos = await library.ask(.placedPhotos, as: Answer.self)?.photos ?? []
                await model.load()
                guard !Task.isCancelled else { return }
                chosen = chosen.filter(Set(photos.map(\.id)).contains)
                // (with the pins, so that the map does not go to all of them first)
                if let photo = photos.first(where: { $0.id == router.mapped }) {
                    chosen = [photo.id]
                    model.target = .init(lat: photo.lat, lon: photo.lon, metres: 2000, jumps: true)
                }
                placed = photos
                router.mapped = nil
            }
            .sheet(item: $sheet) { sheet in
                if let map {
                    switch sheet {
                    case .places: SavedPlacesView(map: map, showPhotos: showPhotos)
                    case .track: TrackView(map: map, photos: library.photos.map(\.id))
                    }
                }
            }
            .confirmationDialog("Download Place Names?", isPresented: $asksToDownload, titleVisibility: .visible) {
                Button("Download") { Task { await download() } }
            } message: {
                Text("The list of towns (3 MB, from GeoNames, CC BY 4.0) is kept on this device. Your photos and where they were taken are not sent anywhere.")
            }
            .alert("Place Names", isPresented: Binding { outcome != nil } set: { if !$0 { outcome = nil } }) { Button("OK") {} } message: { Text(outcome ?? "") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Saved Places", systemImage: "mappin.square") { sheet = .places }.disabled(map == nil).accessibilityIdentifier("map-places")
            Button("GPS Track", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { sheet = .track }.disabled(map == nil).accessibilityIdentifier("map-track")
            Menu("More", systemImage: "ellipsis") {
                Picker("Map", selection: $style) {
                    Text("Standard").tag(Style.standard)
                    Text("Satellite").tag(Style.satellite)
                    Text("Satellite with Names").tag(Style.hybrid)
                }
                Button("Fill In Place Names", systemImage: "text.badge.plus") { Task { await fill() } }.disabled(filling || placed?.isEmpty != false)
            }
            .accessibilityIdentifier("map-more")
        }
    }

    // MARK: Place names

    private nonisolated struct Names: Decodable, Sendable { let downloaded: Bool; let downloading: Bool; let lastError: String? }
    private nonisolated struct Started: Decodable, Sendable { let started: Bool; let job: Int? }
    private nonisolated struct Step: Decodable, Sendable { let active: Bool; let ready: Bool? }

    /// Town and country of every photo in the grid that has a place but no names, as one undo step.
    private func fill() async {
        guard let names = await library.ask(.placeNames, as: Names.self) else { return }
        guard names.downloaded else { return asksToDownload = true }
        guard let started = await library.ask(.fillPlaces, as: Started.self) else { return }
        guard started.started, let job = started.job else { return outcome = String(localized: "All photos with a place have their place names.") }
        filling = true
        defer { filling = false }
        while let step = await library.ask(.fillPlacesStep, as: Step.self), step.active {
            if step.ready == true {
                await library.run(.saveFilledPlaces(job)).value
                return outcome = String(localized: "The photos have the names of the towns they were taken near. You can undo it.")
            }
        }
    }

    private func download() async {
        filling = true
        await library.run(.downloadPlaceNames).value
        var names = await library.ask(.placeNames, as: Names.self)
        while names?.downloading == true, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            names = await library.ask(.placeNames, as: Names.self)
        }
        filling = false
        if names?.downloaded == true { await fill() }
        else if library.failure == nil { library.failure = names?.lastError ?? String(localized: "The place names were not downloaded.") }
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("^[\(chosen.count) photo](inflect: true)").font(.headline)
                Spacer()
                Button("Show in Grid") {
                    library.run(.showOnly(chosen))
                    showPhotos()
                }
                .accessibilityIdentifier("map-show")
                Button("Close", systemImage: "xmark") { chosen = [] }.labelStyle(.iconOnly).frame(width: Design.row, height: Design.row)
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(chosen, id: \.self) { MapThumbnail(photo: $0) }
                }
            }
            .frame(height: 100)
        }
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding()
    }
}

nonisolated struct PlacedPhoto: Decodable, Equatable, Sendable { let id: UInt64; let lat: Double; let lon: Double }

private struct MapThumbnail: View {
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var image: CGImage?

    var body: some View {
        Button { router.edit(photo) } label: {
            Color(.secondarySystemBackground)
                .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                .frame(width: 100, height: 100)
                .clipShape(.rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityLabel(library.photos.first { $0.id == photo }?.name ?? "")
        .accessibilityIdentifier("map-thumbnail")
        .task(id: library.version(of: photo)) { image = try? await library.engine?.thumbnail(photo, longEdge: 256) }
    }
}

/// `MKMapView`, because SwiftUI's map does not gather pins.
private struct ClusterMap: UIViewRepresentable {
    let photos: [PlacedPhoto]
    let places: [SavedPlace]
    let lines: [TrackLine]
    let style: PhotoMapView.Style
    let map: MapModel?
    let engine: Engine?
    let router: Router
    let choose: ([UInt64]) -> Void

    final class Pin: NSObject, MKAnnotation {
        let photo: UInt64
        let coordinate: CLLocationCoordinate2D
        init(_ p: PlacedPhoto) {
            photo = p.id
            coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
        }

        nonisolated deinit {}
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = true
        map.showsScale = true
        map.register(PhotoPinView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier)
        map.register(PhotoPinView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        map.accessibilityIdentifier = "photo-map"
        if let region = router.mapRegion {
            context.coordinator.isBack = true
            map.setRegion(region, animated: false)
        }
        return map
    }

    func updateUIView(_ view: MKMapView, context: Context) {
        let now = context.coordinator
        (now.choose, now.engine, now.map, now.router) = (choose, engine, map, router)
        if now.style != style {
            now.style = style
            view.preferredConfiguration = switch style {
            case .standard: MKStandardMapConfiguration()
            case .satellite: MKImageryMapConfiguration()
            case .hybrid: MKHybridMapConfiguration()
            }
        }
        if now.places != places || now.lines != lines {
            (now.places, now.lines) = (places, lines)
            view.removeOverlays(view.overlays)
            view.addOverlays(lines.map { line in
                let points = line.points.map(\.coordinate)
                let drawn = MKPolyline(coordinates: points, count: points.count)
                drawn.title = line.active ? "active" : nil
                return drawn
            })
            view.addOverlays(places.map { MKCircle(center: $0.coordinate, radius: $0.radius) })
        }
        if now.shown != photos {
            // (the person's part of the map stays when a photo's place changes)
            let isNew = Set(now.shown.map(\.id)).isDisjoint(with: photos.map(\.id))
            now.shown = photos
            view.removeAnnotations(view.annotations)
            let pins = photos.map(Pin.init)
            view.addAnnotations(pins)
            // (nor when they come back to it from another page)
            let isBack = now.isBack
            now.isBack = false
            if isNew, !isBack, !pins.isEmpty, map?.target == nil { view.showAnnotations(pins, animated: false) }
        }
        if let target = map?.target {
            view.setRegion(MKCoordinateRegion(center: .init(latitude: target.lat, longitude: target.lon), latitudinalMeters: target.metres, longitudinalMeters: target.metres), animated: !target.jumps)
            Task { map?.target = nil }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var shown: [PlacedPhoto] = []
        var engine: Engine?
        var choose: ([UInt64]) -> Void = { _ in }
        var places: [SavedPlace] = []
        var lines: [TrackLine] = []
        var style = PhotoMapView.Style.standard
        var map: MapModel?
        var router: Router?
        /// The map shows the part it showed before.
        var isBack = false

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { map?.centre = mapView.centerCoordinate }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            // (the whole world, before the photos are there, is no place to come back to)
            if !shown.isEmpty { router?.mapRegion = mapView.region }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            let renderer: MKOverlayPathRenderer
            if let circle = overlay as? MKCircle {
                renderer = MKCircleRenderer(circle: circle)
                renderer.fillColor = .tintColor.withAlphaComponent(0.15)
            } else if let line = overlay as? MKPolyline {
                renderer = MKPolylineRenderer(polyline: line)
            } else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let isQuiet = overlay is MKPolyline && overlay.title == nil
            renderer.strokeColor = isQuiet ? .systemGray : .tintColor
            renderer.lineWidth = overlay is MKPolyline ? 4 : 2
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            guard !(annotation is MKUserLocation) else { return nil }
            let id = annotation is MKClusterAnnotation ? MKMapViewDefaultClusterAnnotationViewReuseIdentifier : MKMapViewDefaultAnnotationViewReuseIdentifier
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id, for: annotation)
            (view as? PhotoPinView)?.show(photos(of: annotation), engine: engine)
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
            choose(photos(of: annotation))
            mapView.deselectAnnotation(annotation, animated: false)
        }

        private func photos(of annotation: any MKAnnotation) -> [UInt64] {
            if let cluster = annotation as? MKClusterAnnotation { return cluster.memberAnnotations.compactMap { ($0 as? Pin)?.photo } }
            return (annotation as? Pin).map { [$0.photo] } ?? []
        }

        nonisolated deinit {}
    }
}

/// A photo's picture as its pin, with a count when it stands for several.
private final class PhotoPinView: MKAnnotationView {
    private let picture = UIImageView()
    private let count = UILabel()
    private var loading: Task<Void, Never>?

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 56, height: 56)
        picture.frame = bounds
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.backgroundColor = .secondarySystemBackground
        picture.layer.cornerRadius = 10
        picture.layer.borderWidth = 2
        picture.layer.borderColor = UIColor.white.cgColor
        count.font = .preferredFont(forTextStyle: .caption1)
        count.textColor = .white
        count.backgroundColor = .tintColor
        count.textAlignment = .center
        count.layer.cornerRadius = 10
        count.clipsToBounds = true
        addSubview(picture)
        addSubview(count)
        collisionMode = .rectangle
        clusteringIdentifier = "photo"
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("made in code") }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        picture.image = nil
    }

    func show(_ photos: [UInt64], engine: Engine?) {
        clusteringIdentifier = "photo"
        displayPriority = .required
        count.isHidden = photos.count < 2
        count.text = photos.count.formatted()
        let width = max(20, count.intrinsicContentSize.width + 10)
        count.frame = CGRect(x: bounds.width - width + 8, y: -8, width: width, height: 20)
        accessibilityLabel = counted("^[\(photos.count) photo](inflect: true)")
        guard let first = photos.first, let engine else { return }
        loading = Task { [weak self] in
            guard let image = try? await engine.thumbnail(first, longEdge: 192), !Task.isCancelled else { return }
            self?.picture.image = UIImage(cgImage: image)
        }
    }

    nonisolated deinit {}
}
