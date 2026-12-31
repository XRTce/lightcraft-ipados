import LightCraftBridge
import MapKit
import SwiftUI

/// Where the photos were taken: a small map, the names of the place, and setting it by hand.
struct PlaceSection: View {
    let info: PhotoInfo
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var picking = false
    @State private var asksToDownload = false
    @State private var filling = false
    @State private var saving = false

    var body: some View {
        PanelSection(String(localized: "Place"), id: "info.place", isOpen: true) {
            VStack(alignment: .leading, spacing: 4) {
                if !info.places.isEmpty {
                    Map(initialPosition: .automatic, interactionModes: []) {
                        ForEach(Array(info.places.enumerated()), id: \.offset) { _, place in
                            Marker("", systemImage: "photo", coordinate: place.coordinate)
                        }
                    }
                    .frame(height: 150)
                    .clipShape(.rect(cornerRadius: 10))
                    .accessibilityLabel("Map with the photos’ places")
                    if info.placed < info.count { Text("Without a place: ^[\(Int(info.count - info.placed)) photo](inflect: true)").font(.caption).foregroundStyle(Design.quiet) }
                }
                HStack {
                    Button(info.placed == 0 ? "Choose Place…" : "Change Place…", systemImage: "mappin.and.ellipse") { picking = true }
                        .accessibilityIdentifier("info-place")
                    Spacer()
                    Menu {
                        if info.placed > 0 {
                            Button("Show in Map", systemImage: "map") {
                                router.mapped = ids.first
                                router.show(.map)
                            }
                            .accessibilityIdentifier("place-map")
                        }
                        if info.placed > 0 { Button("Fill In Place Names", systemImage: "text.badge.plus") { Task { await fill() } } }
                        Section {
                            if let place = info.places.first {
                                Button("Copy Coordinates", systemImage: "doc.on.doc") { UIPasteboard.general.string = Coordinates.text(place.coordinate) }
                            }
                            Button("Paste Coordinates", systemImage: "doc.on.clipboard") { Task { await paste() } }
                        }
                        if info.placed > 0 {
                            Button("Save This Place…", systemImage: "mappin.square") { saving = true }
                            Button("Remove Place", systemImage: "trash", role: .destructive) { library.run(.removePlace(of: ids)) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: Design.row, height: Design.row).contentShape(.rect)
                    }
                    .accessibilityLabel("More for Place")
                    .accessibilityIdentifier("place-more")
                }
                .font(.subheadline)
                .frame(minHeight: Design.row)
                if filling { ProgressView("Filling in place names…") }
                ForEach([("location", "Location"), ("city", "City"), ("state", "State or Province"), ("country", "Country")] as [(String, LocalizedStringResource)], id: \.0) { id, title in
                    if let field = info.texts.first(where: { $0.id == id }) { InfoTextField(title: String(localized: title), field: field, ids: ids) }
                }
            }
        }
        .sheet(isPresented: $picking) { PlacePicker(start: info.places.first?.coordinate, ids: ids) }
        .sheet(isPresented: $saving) {
            if let place = info.places.first { SavedPlaceForm(place: SavedPlace(at: place.coordinate, name: info.texts.first { $0.id == "location" && !$0.mixed }?.value ?? "")) {} }
        }
        .confirmationDialog("Download Place Names?", isPresented: $asksToDownload, titleVisibility: .visible) {
            Button("Download") { Task { await download() } }
        } message: {
            Text("The list of towns (3 MB, from GeoNames, CC BY 4.0) is kept on this device. Your photos and where they were taken are not sent anywhere.")
        }
    }

    private nonisolated struct Status: Decodable, Sendable { let downloaded: Bool; let downloading: Bool; let lastError: String? }
    private nonisolated struct Filled: Decodable, Sendable { let looked: Int; let found: Int }

    private nonisolated struct Found: Decodable, Sendable {
        nonisolated struct Point: Decodable, Sendable { let lat: Double; let lon: Double }
        let coordinates: Point?
    }

    /// Coordinates as maps and other apps write them.
    private func paste() async {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            library.failure = String(localized: "There are no coordinates to paste.")
            return
        }
        // (a text that is no coordinates is looked up as a town, which may need the list of towns: neither is a place to paste)
        guard let point = try? await library.engine?.ask(.findPlace(String(text.prefix(200))), as: Found.self).coordinates else {
            library.failure = String(localized: "“\(String(text.prefix(60)))” is not a pair of coordinates like 46.62, 8.04.")
            return
        }
        library.run(.setPlace(latitude: point.lat, longitude: point.lon, of: ids))
    }

    private func fill() async {
        guard let status = await library.ask(.placeNames, as: Status.self) else { return }
        guard status.downloaded else {
            asksToDownload = true
            return
        }
        filling = true
        let result = await library.ask(.fillPlaceNames(of: ids), as: Filled.self)
        filling = false
        if let result, result.found < result.looked {
            library.failure = String(localized: "No town is near \(result.looked - result.found) of the photos. Their place names are unchanged.")
        }
    }

    private func download() async {
        filling = true
        await library.run(.downloadPlaceNames).value
        var status = await library.ask(.placeNames, as: Status.self)
        while status?.downloading == true, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            status = await library.ask(.placeNames, as: Status.self)
        }
        filling = false
        if status?.downloaded == true { await fill() }
        else if library.failure == nil { library.failure = status?.lastError ?? String(localized: "The place names were not downloaded.") }
    }
}

nonisolated enum Coordinates {
    /// Six decimals are a hand's width.
    static func text(_ c: CLLocationCoordinate2D) -> String { String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), c.latitude, c.longitude) }
}

extension Place {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// A map to move under a pin in its middle.
struct PlacePicker: View {
    let start: CLLocationCoordinate2D?
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var centre: CLLocationCoordinate2D?
    @State private var search = ""

    var body: some View {
        NavigationStack {
            Map(position: $camera)
                .mapControls { MapCompass() }
                .onMapCameraChange(frequency: .continuous) { centre = $0.region.center }
                .overlay {
                    Image(systemName: "mappin").font(.largeTitle).foregroundStyle(.red).shadow(radius: 2).offset(y: -16).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .searchable(text: $search, prompt: "Place or Address")
                .onSubmit(of: .search) { Task { await find() } }
                .navigationTitle("Choose Place")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Set Place") {
                            if let centre { library.run(.setPlace(latitude: centre.latitude, longitude: centre.longitude, of: ids)) }
                            dismiss()
                        }
                        .disabled(centre == nil)
                    }
                }
        }
        .presentationSizing(.page)
        .onAppear {
            if let start { camera = .region(MKCoordinateRegion(center: start, latitudinalMeters: 2000, longitudinalMeters: 2000)) }
        }
    }

    private func find() async {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = search
        await library.report {
            let found = try await MKLocalSearch(request: request).start()
            camera = .region(found.boundingRegion)
        }
    }
}
