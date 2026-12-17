// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// An event's photos on live (plan A8): a grid of thumbnails, filtered by car, that opens each
/// photo large with its caption, cars and credit. The grid adapts to any width (phone, iPad,
/// split screen), and the list follows live while the screen is open.
struct EventPhotosGalleryView: View {
    let model: LiveEventModel
    let clubURL: URL
    /// The car to show, nil for every photo.
    @State private var car: Int?
    @State private var open: LivePhoto?

    init(model: LiveEventModel, clubURL: URL, car: Int? = nil) {
        self.model = model
        self.clubURL = clubURL
        _car = State(initialValue: car)
    }

    private var shown: [LivePhoto] {
        guard let car else { return model.photos }
        return LivePhotos.of(car: car, in: model.photos)
    }

    private var cars: [ResultDriver] { LivePhotos.cars(in: model.photos, drivers: model.drivers) }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 220), spacing: 4)], spacing: 4) {
                ForEach(shown) { photo in
                    Button {
                        open = photo
                    } label: {
                        PhotoThumb(photo: photo)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(for: photo))
                }
            }
            .padding(4)
        }
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView(
                    "No photos", systemImage: "photo.on.rectangle",
                    description: Text(car == nil ? "Photos show here once the club shares them." : "No photos of this car yet."))
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !cars.isEmpty {
                Menu {
                    Picker("Car", selection: $car) {
                        Text("Every car").tag(Int?.none)
                        ForEach(cars) { d in
                            Text("#\(d.carNumber) \(d.className)").tag(Optional(d.id))
                        }
                    }
                } label: {
                    Label("Car", systemImage: car == nil
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
        }
        .refreshable { await model.loadPhotos() }
        .onAppear { model.attach() }
        .onDisappear { model.detach() }
        .fullScreenCover(item: $open) { photo in
            PhotoPager(photos: shown, start: photo, model: model, clubURL: clubURL)
        }
    }

    private var title: String {
        guard let car else { return "Photos (\(model.photos.count))" }
        guard let d = model.driver(car) else { return "Photos (\(shown.count))" }
        return "#\(d.carNumber) photos"
    }

    private func label(for photo: LivePhoto) -> String {
        let cars = photo.participantIds.compactMap { model.driver($0).map { "#\($0.carNumber)" } }
        let what = photo.isCarPhoto ? "Car photo" : "Photo"
        return ([what, photo.caption] + cars).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A square thumbnail, cropped to fill.
struct PhotoThumb: View {
    let photo: LivePhoto

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: photo.thumbUrl) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    case .failure: Image(systemName: "photo").foregroundStyle(.secondary)
                    default: ProgressView()
                    }
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if photo.isCarPhoto {
                    Image(systemName: "car.fill")
                        .font(.caption)
                        .padding(4)
                        .background(.ultraThinMaterial, in: .rect(cornerRadius: 4))
                        .padding(4)
                }
            }
    }
}

/// Photos one at a time, full screen: swipe for the next, caption and cars below, Report.
struct PhotoPager: View {
    let photos: [LivePhoto]
    let model: LiveEventModel
    let clubURL: URL
    @State private var current: Int
    @State private var reporting: LivePhoto?
    private var reported: Set<Int> { model.reportedPhotos }
    @Environment(\.dismiss) private var dismiss

    init(photos: [LivePhoto], start: LivePhoto, model: LiveEventModel, clubURL: URL) {
        self.photos = photos
        self.model = model
        self.clubURL = clubURL
        _current = State(initialValue: start.id)
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $current) {
                ForEach(photos) { photo in
                    LargePhoto(photo: photo)
                        .tag(photo.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(.black)
            .safeAreaInset(edge: .bottom) { details }
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle(position)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if let photo = shownPhoto {
                        Button {
                            reporting = photo
                        } label: {
                            Label("Report", systemImage: reported.contains(photo.id) ? "flag.fill" : "flag")
                        }
                        .disabled(reported.contains(photo.id))
                    }
                }
            }
            .sheet(item: $reporting) { photo in
                PhotoReportSheet(photo: photo, pathId: model.pathId, clubURL: clubURL) {
                    model.markReported(photo.id)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var shownPhoto: LivePhoto? { photos.first { $0.id == current } }

    private var position: String {
        guard let index = photos.firstIndex(where: { $0.id == current }) else { return "" }
        return "\(index + 1) of \(photos.count)"
    }

    @ViewBuilder private var details: some View {
        if let photo = shownPhoto {
            let cars = photo.participantIds.compactMap { model.driver($0) }
            let lines = [
                photo.caption,
                cars.map { "#\($0.carNumber) \($0.name)" }.joined(separator: ", "),
                photo.credit.isEmpty ? "" : "Photo: \(photo.credit)",
            ].filter { !$0.isEmpty }
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lines, id: \.self) { Text($0) }
                    if reported.contains(photo.id) {
                        Text("Thanks. The club’s admins will look at it.").foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.ultraThinMaterial)
            }
        }
    }
}

/// One photo, fitted to the screen, the thumbnail standing in while the large copy loads.
struct LargePhoto: View {
    let photo: LivePhoto

    var body: some View {
        AsyncImage(url: photo.url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
            case .failure:
                Label("Can’t load this photo", systemImage: "wifi.slash").foregroundStyle(.secondary)
            default:
                AsyncImage(url: photo.thumbUrl) { thumb in
                    thumb.resizable().scaledToFit()
                } placeholder: {
                    ProgressView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Asks the club's admins to look at a photo, as live's Report button does.
struct PhotoReportSheet: View {
    let photo: LivePhoto
    let pathId: String
    let clubURL: URL
    let onSent: () -> Void
    @State private var reason: PhotoReportReason?
    @State private var note = ""
    @State private var sending = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Why should the club look at this photo?") {
                    Picker("Reason", selection: $reason) {
                        ForEach(PhotoReportReason.allCases) { Text($0.label).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section("Anything else they should know (optional)") {
                    TextField("Note", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                        .onChange(of: note) { _, text in note = Self.capped(text) }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Report photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { Task { await send() } }
                        .disabled(reason == nil || sending)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// At most 500 UTF-16 units, as live counts them, cut at a whole character.
    static func capped(_ text: String) -> String {
        var t = text
        while t.utf16.count > 500 { t.removeLast() }
        return t
    }

    private func send() async {
        guard let reason else { return }
        sending = true
        defer { sending = false }
        do {
            try await LiveClient(baseURL: clubURL).reportPhoto(
                pathId: pathId, photoId: photo.id, reason: reason,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines))
            onSent()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
