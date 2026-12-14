// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// An entry's car photo in a row: the thumbnail, which opens large, or a button to take one.
/// Nothing at all when photos are off, or when there's none and this role can't take one.
struct CarPhotoSpot: View {
    let entry: Entry
    @Environment(CarPhotos.self) private var photos: CarPhotos?

    var body: some View {
        if let photos {
            switch photos.spot(of: entry) {
            case .empty:
                if photos.canEdit { takeButton(photos) }
            case .preparing:
                frame { ProgressView() }
                    .accessibilityLabel("Saving the photo of car \(entry.carNumber)")
            case .waiting(let item):
                openButton(photos, label: "Photo of car \(entry.carNumber), waiting to send") {
                    LocalPhoto(file: photos.uploads.file(item, .thumb), fill: true)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .orange)
                                .padding(3)
                        }
                }
            case .photo(let id):
                openButton(photos, label: "Photo of car \(entry.carNumber)") {
                    ServerPhoto(images: photos.images, id: id, copy: .thumb, eventId: photos.eventId, fill: true)
                }
            }
        }
    }

    private func takeButton(_ photos: CarPhotos) -> some View {
        Button {
            photos.taking = .init(entry: entry, source: .camera)
        } label: {
            frame { Image(systemName: "camera").font(.title3).foregroundStyle(.tint) }
        }
        .buttonStyle(.plain)
        .contextMenu { PhotoSourceButtons { photos.taking = .init(entry: entry, source: $0) } }
        .accessibilityLabel("Take photo of car \(entry.carNumber)")
    }

    private func openButton(
        _ photos: CarPhotos, label: String, @ViewBuilder picture: () -> some View
    ) -> some View {
        Button {
            photos.viewing = entry
        } label: {
            frame(content: picture)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func frame(@ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(width: 72, height: 54)
            .background(Color(.tertiarySystemFill))
            .clipShape(.rect(cornerRadius: 8))
            .contentShape(.rect)
            // In a row lined up on its text, a photo would sit with its bottom edge on the line,
            // and move the row when it arrives. This keeps every state level with the car number.
            .alignmentGuide(.firstTextBaseline) { $0[.top] + 36 }
    }
}

/// "Take photo" and "Choose from library".
struct PhotoSourceButtons: View {
    let choose: (PhotoSource) -> Void

    var body: some View {
        Button("Take photo", systemImage: "camera") { choose(.camera) }
        Button("Choose from library", systemImage: "photo.on.rectangle") { choose(.library) }
    }
}

/// A photo still on this device.
struct LocalPhoto: View {
    let file: URL
    var fill = false
    @State private var image: UIImage?

    var body: some View {
        Picture(image: image, fill: fill)
            .task(id: file) {
                let file = file
                image = await Task.detached { (try? Data(contentsOf: file)).flatMap(PhotoImages.decode) }.value
            }
    }
}

/// A photo on RM. Out of range it keeps trying while it's on screen.
struct ServerPhoto: View {
    let images: PhotoImages
    let id: Int
    let copy: PhotoCopy
    let eventId: Int
    var fill = false
    @State private var loaded: (id: Int, image: UIImage)?
    @State private var missing = false

    var body: some View {
        let image = loaded?.id == id ? loaded?.image : images.ready(id, copy, eventId: eventId)
        Group {
            if image == nil, missing {
                Image(systemName: "photo.badge.exclamationmark")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Photo not available")
            } else {
                Picture(image: image, fill: fill)
            }
        }
        .task(id: id) {
            missing = false
            while !Task.isCancelled {
                do {
                    loaded = (id, try await images.image(id, copy, eventId: eventId))
                    return
                } catch RMError.server(let status, let code, _) where status == 404 && code == "not_found" {
                    missing = true
                    return
                } catch {
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }
}

private struct Picture: View {
    let image: UIImage?
    let fill: Bool

    var body: some View {
        if let image {
            // Filled from an overlay: a filling image is wider than its frame, and would take
            // taps meant for its neighbours.
            if fill {
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipped()
            } else {
                Image(uiImage: image).resizable().scaledToFit()
            }
        } else {
            ProgressView()
        }
    }
}

extension View {
    /// Car photos for a role's screen: what the rows' `CarPhotoSpot`s use, the camera, and the
    /// large photo. `photos` is nil while photos are off. `entries` is the screen's live list, so
    /// an open photo follows its entry.
    func carPhotos(_ photos: CarPhotos?, entries: [Entry]) -> some View {
        modifier(CarPhotoSheets(photos: photos, entries: entries))
    }
}

/// The camera and the large photo belong to the screen, not a row: a row can leave the list
/// (someone else checks the driver in) while its photo is being taken.
private struct CarPhotoSheets: ViewModifier {
    let photos: CarPhotos?
    let entries: [Entry]

    func body(content: Content) -> some View {
        let taking = photos?.taking
        content
            .environment(photos)
            .onChange(of: entries) { _, new in photos?.entriesChanged(new) }
            .photoCapture(source: Binding(
                get: { photos?.taking?.source },
                set: { if $0 == nil { photos?.taking = nil } })
            ) { photo in
                guard let photos, let taking else { return }
                Task { await photos.add(photo, for: taking.entry) }
            }
            .sheet(item: Binding(get: { photos?.viewing }, set: { photos?.viewing = $0 })) { opened in
                if let photos {
                    CarPhotoSheet(photos: photos, entry: entries.first { $0.id == opened.id } ?? opened)
                }
            }
            .alert("Photo not saved", isPresented: Binding(
                get: { message != nil && photos?.viewing == nil },
                set: { if !$0 { clearMessage() } })
            ) {
                Button("OK") {}
            } message: {
                Text(message ?? "")
            }
    }

    private var message: String? { photos?.problem ?? (photos?.canEdit == true ? photos?.uploads.lastRefusal : nil) }

    private func clearMessage() {
        photos?.problem = nil
        photos?.uploads.lastRefusal = nil
    }
}

/// The car large, to be sure it's the right one; the desks can retake or remove it.
private struct CarPhotoSheet: View {
    let photos: CarPhotos
    let entry: Entry
    @Environment(\.dismiss) private var dismiss
    @State private var source: PhotoSource?
    @State private var confirming = false
    @State private var removing = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                picture
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel("Photo of car \(entry.carNumber)")
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("carPhotoLarge")
                Text([entry.className, entry.car].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                if let status {
                    Label(status, systemImage: "arrow.up.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
                if let problem = photos.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                if photos.canEdit {
                    HStack(spacing: 12) {
                        Menu {
                            PhotoSourceButtons { source = $0 }
                        } label: {
                            ActionLabel(title: "Replace", systemImage: "camera", fill: true)
                        }
                        Button(role: .destructive) {
                            confirming = true
                        } label: {
                            ActionLabel(title: "Remove", systemImage: "trash", fill: true)
                        }
                        .disabled(removing)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                }
            }
            .padding()
            .navigationTitle("#\(entry.carNumber) \(entry.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .photoCapture(source: $source) { photo in
            Task { await photos.add(photo, for: entry) }
            dismiss()
        }
        .confirmationDialog("Remove this car’s photo?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Remove photo", role: .destructive) {
                Task {
                    removing = true
                    if await photos.removePhoto(of: entry) { dismiss() }
                    removing = false
                }
            }
        }
    }

    @ViewBuilder private var picture: some View {
        switch photos.spot(of: entry) {
        case .waiting(let item):
            LocalPhoto(file: photos.uploads.file(item, .display))
        case .photo(let id):
            ServerPhoto(images: photos.images, id: id, copy: .display, eventId: photos.eventId)
        case .preparing:
            ProgressView()
        case .empty:
            ContentUnavailableView("No photo", systemImage: "car")
        }
    }

    private var status: String? {
        guard case .waiting(let item) = photos.spot(of: entry) else { return nil }
        if photos.uploads.needSignIn.contains(item.id) { return "Sign in again with the PIN to send this photo." }
        if photos.uploads.serverDiskLow { return "The timing computer is low on disk space. This photo will be sent once there’s room." }
        return "Waiting to send"
    }
}
