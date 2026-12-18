// SPDX-License-Identifier: MPL-2.0
import PhotosUI
import SwiftUI

/// Event photos: sending them for anyone at the event, and checking them for approvers.
struct EventPhotosScreen: View {
    let event: Event
    @Environment(AppModel.self) private var app
    @State private var model: EventPhotosModel?
    @State private var review: PhotoReviewModel?
    @State private var noAnnouncements = AnnouncementFeed()
    @State private var checking = true

    private var mayReview: Bool { app.mayReviewPhotos(event) }

    var body: some View {
        Group {
            if let model, let images = app.photoImages {
                VStack(spacing: 0) {
                    if mayReview {
                        Picker("Show", selection: $checking) {
                            Text("Check photos").tag(true)
                            Text("Send photos").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                    if let review, mayReview, checking {
                        PhotoReviewView(model: review, images: images, cars: model.cars, limits: model.limits)
                    } else {
                        SendPhotosView(model: model, images: images)
                    }
                }
                .background(Color(.systemGroupedBackground))
                // On both pages. Someone who only sends photos follows nothing live; Results has them.
                .announcements(review?.link.announcements ?? noAnnouncements)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Event photos")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Kept by the app while the screen is on the path: the camera covers this screen, and
            // a fold can build it again (ScreenModels).
            let route = Route.eventPhotos(event)
            guard let client = app.client, let uploads = app.photoUploads else { return }
            model = app.screens.model(for: route) {
                EventPhotosModel(event: event, service: client, uploads: uploads) { permissions in
                    app.replacedSignIn(with: permissions)
                }
            }
            if mayReview {
                review = app.screens.model(for: route) {
                    let checks = PhotoReviewModel(
                        event: event, service: client, realtime: SocketIOClient(baseURL: client.baseURL))
                    checks.link.announcementsOf = app.announcements(of: event)
                    checks.start()
                    return checks
                }
            }
        }
        // The sign-in was swapped for one that only sends photos: no more checking.
        .onChange(of: mayReview) { _, may in
            guard !may else { return }
            app.screens.drop(PhotoReviewModel.self, for: .eventPhotos(event))
            review = nil
        }
        // News of photos waiting for approval: visitors have no live stream for it.
        .task(id: model == nil) {
            while !Task.isCancelled, let model {
                await model.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}

/// Take or pick photos, say what's in them, and see what became of them.
struct SendPhotosView: View {
    @Bindable var model: EventPhotosModel
    let images: PhotoImages
    @State private var picked: [PhotosPickerItem] = []
    @State private var source: PhotoSource?
    @State private var draft: Draft?
    @State private var pin = ""
    @State private var busy = false

    /// Photos chosen, on their way to the form.
    struct Draft: Identifiable {
        let id = UUID()
        let photos: [PickedPhoto]
    }

    var body: some View {
        List {
            Section { gate }
            if let problem = model.problem ?? model.uploads.lastRefusal {
                Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
            if model.preparing > 0 || !model.waiting.isEmpty {
                Section("On this device") {
                    if model.preparing > 0 {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Getting \(model.preparing) photo\(model.preparing == 1 ? "" : "s") ready…")
                        }
                    }
                    ForEach(model.waiting) { item in
                        PhotoRow(
                            title: "Waiting to send", note: model.uploads.notes[item.id],
                            caption: item.photo.caption ?? "", cars: "", tint: .orange
                        ) { LocalPhoto(file: model.uploads.file(item, .thumb), fill: true) }
                        .swipeActions { Button("Remove", role: .destructive) { model.cancel(item) } }
                    }
                }
            }
            if !model.sent.isEmpty {
                Section("Sent") {
                    ForEach(model.sent) { photo in
                        PhotoRow(
                            title: Self.title(photo.status), caption: photo.caption, cars: photo.carList,
                            tint: photo.status == .approved ? .green : .secondary
                        ) { ServerPhoto(images: images, id: photo.id, copy: .thumb, eventId: model.event.id, fill: true) }
                        .swipeActions {
                            if photo.status == .waiting {
                                Button("Remove", role: .destructive) { Task { await model.remove(photo) } }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await model.refresh(everything: true) }
        .photoCapture(source: $source) { photo in draft = Draft(photos: [photo]) }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            draft = Draft(photos: items.map(PickedPhoto.library))
            picked = []
        }
        .sheet(item: $draft) { draft in
            PhotoDetailsSheet(model: model, photos: draft.photos)
        }
    }

    static func title(_ status: EventPhoto.Status) -> String {
        switch status {
        case .uploading: "Sending"
        case .waiting: "Waiting for approval"
        case .approved: "Shown"
        case .hidden, .rejected: "Not used"
        }
    }

    @ViewBuilder private var gate: some View {
        switch model.gate {
        case .loading:
            HStack(spacing: 10) {
                ProgressView()
                Text("Asking the timing computer…")
            }
        case .unreachable(let why):
            Label(why, systemImage: "wifi.slash").foregroundStyle(.orange)
        case .off:
            Text("This club isn’t taking photos.").foregroundStyle(.secondary)
        case .closed:
            Text("Photos can be sent on the event’s day only.").foregroundStyle(.secondary)
        case .otherSignIn:
            Text("You’re signed in for another event. Sign out there to send photos here.")
            Button("Sign out and continue") { run { await model.signOut() } }
                .disabled(busy)
        case .pin:
            Text("Enter the Photo PIN from the photo sign, or ask the organizer.")
            SecureField("6-digit Photo PIN", text: $pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.title2.monospacedDigit())
                .onChange(of: pin) { _, new in pin = String(new.filter(\.isNumber).prefix(6)) }
                .accessibilityIdentifier("photoPin")
            Button("Continue") {
                run {
                    await model.signIn(pin: pin)
                    pin = ""
                }
            }
            .disabled(pin.count != 6 || busy)
        case .ready:
            Button {
                source = .camera
            } label: {
                Label("Take a photo", systemImage: "camera")
            }
            PhotosPicker(selection: $picked, maxSelectionCount: 20, matching: .images, preferredItemEncoding: .current) {
                Label("Choose photos", systemImage: "photo.on.rectangle")
            }
            .accessibilityIdentifier("choosePhotos")
            if model.info?.needsApproval == true {
                Text("Photos show once the event’s team approves them.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task {
            await work()
            busy = false
        }
    }
}

private struct PhotoRow<Thumb: View>: View {
    let title: String
    var note: String?
    let caption: String
    let cars: String
    let tint: Color
    @ViewBuilder let thumb: () -> Thumb

    var body: some View {
        HStack(spacing: 12) {
            thumb()
                .frame(width: 72, height: 54)
                .background(Color(.tertiarySystemFill))
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.bold()).foregroundStyle(tint)
                if let note { Text(note).font(.caption) }
                if !caption.isEmpty { Text(caption).font(.subheadline).lineLimit(2) }
                if !cars.isEmpty { Text(cars).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What's in the photos about to be sent: the same for all of them.
private struct PhotoDetailsSheet: View {
    let model: EventPhotosModel
    let photos: [PickedPhoto]
    @Environment(\.dismiss) private var dismiss
    @AppStorage("AXtimePhotoCredit") private var credit = ""
    @State private var caption = ""
    @State private var cars: Set<Int> = []
    @State private var allowed = false

    var body: some View {
        NavigationStack {
            Form {
                PhotoDetailFields(
                    caption: $caption, credit: $credit, cars: $cars, entries: model.cars, limits: model.limits)
                Section {
                    Toggle(
                        "The club may show \(photos.count == 1 ? "this photo" : "these photos") on its results pages, and I took \(photos.count == 1 ? "it" : "them") or may share \(photos.count == 1 ? "it" : "them").",
                        isOn: $allowed)
                        .accessibilityIdentifier("photoConsent")
                } footer: {
                    Text("The place a photo was taken stays on this device.")
                }
            }
            .navigationTitle(photos.count == 1 ? "1 photo" : "\(photos.count) photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        Task { await model.send(photos, cars: cars.sorted(), caption: caption, credit: credit) }
                        dismiss()
                    }
                    .disabled(!allowed)
                    .accessibilityIdentifier("sendPhotos")
                }
            }
        }
        // A camera photo exists nowhere else yet: no losing it to a swipe.
        .interactiveDismissDisabled()
    }
}

/// Caption, credit and car tags, for sending and for checking.
struct PhotoDetailFields: View {
    @Binding var caption: String
    @Binding var credit: String
    @Binding var cars: Set<Int>
    let entries: [Entry]
    let limits: PhotoUploadInfo.Limits

    var body: some View {
        Section {
            TextField("Caption (optional)", text: $caption, axis: .vertical)
                .onChange(of: caption) { _, new in caption = fitted(new, limits.caption) }
                .accessibilityIdentifier("photoCaption")
            TextField("Photo by (optional)", text: $credit)
                .textContentType(.name)
                .onChange(of: credit) { _, new in credit = fitted(new, limits.credit) }
            NavigationLink {
                CarTagPicker(cars: $cars, entries: entries, limit: limits.cars)
            } label: {
                LabeledContent("Cars in the picture", value: tags)
            }
            .accessibilityIdentifier("photoCars")
        }
    }

    private var tags: String {
        let numbers = entries.filter { cars.contains($0.id) }.map { "#\($0.carNumber)" }
        return numbers.isEmpty ? "None" : numbers.joined(separator: ", ")
    }
}

/// The text cut to RM's limit. RM counts as JavaScript does, where an emoji is two or more.
func fitted(_ text: String, _ limit: Int) -> String {
    var text = text
    while text.utf16.count > limit { text.removeLast() }
    return text
}

/// Tick the cars in a photo, by number, class or car.
private struct CarTagPicker: View {
    @Binding var cars: Set<Int>
    let entries: [Entry]
    let limit: Int
    @State private var search = ""

    var body: some View {
        List(found) { entry in
            let on = cars.contains(entry.id)
            Button {
                if on { cars.remove(entry.id) } else { cars.insert(entry.id) }
            } label: {
                HStack(spacing: 12) {
                    Text(entry.carNumber).font(.title2.bold().monospacedDigit()).frame(minWidth: 56, alignment: .leading)
                    Text([entry.className, entry.car].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if on { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!on && cars.count >= limit)
            .accessibilityLabel("Car \(entry.carNumber), \(entry.className)")
            .accessibilityAddTraits(on ? .isSelected : [])
        }
        .overlay {
            if found.isEmpty { ContentUnavailableView("No cars", systemImage: "car") }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Car number, class or car")
        .navigationTitle("Cars in the picture")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var found: [Entry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter {
            $0.carNumber.lowercased().hasPrefix(q) || $0.className.lowercased() == q || $0.car.lowercased().contains(q)
        }
    }
}
