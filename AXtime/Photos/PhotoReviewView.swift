// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Checking event photos: tick several and approve them, or open one to decide.
struct PhotoReviewView: View {
    @Bindable var model: PhotoReviewModel
    let images: PhotoImages
    let cars: [Entry]
    let limits: PhotoUploadInfo.Limits
    @State private var open: EventPhoto?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Photos", selection: $model.filter) {
                    ForEach(PhotoReviewModel.Filter.allCases) { f in
                        Text("\(f.rawValue) (\(model.count(f)))").tag(f)
                    }
                }
                .pickerStyle(.segmented)
                if let problem = model.problem ?? model.refusal {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                if model.list.isEmpty {
                    ContentUnavailableView(emptyTitle, systemImage: "photo")
                        .padding(.top, 40)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    ForEach(model.list) { photo in tile(photo) }
                }
            }
            .padding()
        }
        .refreshable { await model.reload() }
        .safeAreaInset(edge: .bottom) {
            if !model.selected.isEmpty {
                Button {
                    Task { await model.approveSelected() }
                } label: {
                    ActionLabel(title: "Approve \(model.selected.count)", systemImage: "checkmark", fill: true)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(.green)
                .controlSize(.large)
                .disabled(model.isSaving)
                .padding()
                .background(.bar)
                .accessibilityIdentifier("approveSelected")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LiveBadge(isLive: model.isLive, waiting: 0) }
        }
        .sheet(item: $open) { photo in
            PhotoReviewSheet(model: model, images: images, photo: photo, cars: cars, limits: limits)
        }
    }

    private var emptyTitle: String {
        switch model.filter {
        case .waiting: "No photos to check"
        case .approved: "No photos shown yet"
        case .hidden: "No hidden photos"
        }
    }

    private func tile(_ photo: EventPhoto) -> some View {
        let name = photo.cars.isEmpty ? "Photo \(photo.id)" : "Photo \(photo.id), \(photo.carList)"
        let ticked = model.selected.contains(photo.id)
        return Button {
            model.refusal = nil  // Not about this photo.
            open = photo
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ServerPhoto(images: images, id: photo.id, copy: .thumb, eventId: model.event.id, fill: true)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(.rect(cornerRadius: 10))
                Text(photo.carList.isEmpty ? " " : photo.carList)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .overlay(alignment: .topTrailing) {
            if photo.status == .waiting {
                Button {
                    model.toggle(photo)
                } label: {
                    Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, ticked ? Color.green : .white)
                        .font(.title)
                        .shadow(radius: 2)
                        .frame(width: 48, height: 48)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tick \(name)")
                .accessibilityAddTraits(ticked ? .isSelected : [])
            }
        }
    }
}

/// One photo large, with its caption, credit and car tags to fix, and the decision.
private struct PhotoReviewSheet: View {
    let model: PhotoReviewModel
    let images: PhotoImages
    let photo: EventPhoto
    let cars: [Entry]
    let limits: PhotoUploadInfo.Limits
    @Environment(\.dismiss) private var dismiss
    @State private var caption: String
    @State private var credit: String
    @State private var tagged: Set<Int>
    @State private var rejecting = false
    @State private var blocking = false

    init(model: PhotoReviewModel, images: PhotoImages, photo: EventPhoto, cars: [Entry], limits: PhotoUploadInfo.Limits) {
        self.model = model
        self.images = images
        self.photo = photo
        self.cars = cars
        self.limits = limits
        _caption = State(initialValue: photo.caption)
        _credit = State(initialValue: photo.credit)
        _tagged = State(initialValue: Set(photo.cars.map(\.participantId)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ServerPhoto(images: images, id: photo.id, copy: .display, eventId: model.event.id)
                        .frame(maxWidth: .infinity, minHeight: 220, maxHeight: 420)
                        .listRowInsets(EdgeInsets())
                }
                if let refusal = model.refusal {
                    Section { Label(refusal, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
                Section {
                    if photo.status != .approved {
                        decision("Approve", "checkmark", .green) { save(.approved) }
                    }
                    if photo.status != .hidden {
                        decision("Hide", "eye.slash", .orange) { save(.hidden) }
                    }
                    decision("Reject", "trash", .red) { rejecting = true }
                    if photo.fromVisitor == true {
                        decision("Block this sender", "hand.raised", .red) { blocking = true }
                    }
                }
                .disabled(model.isSaving)
                PhotoDetailFields(caption: $caption, credit: $credit, cars: $tagged, entries: taggable, limits: limits)
            }
            .navigationTitle("Photo \(photo.id)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(nil) }.disabled(edit(nil).isEmpty || model.isSaving)
                }
            }
            .confirmationDialog("Reject this photo?", isPresented: $rejecting, titleVisibility: .visible) {
                Button("Reject photo", role: .destructive) { save(.rejected) }
            } message: {
                Text("This can’t be undone. The photo is deleted after a week.")
            }
            .confirmationDialog("Block this sender?", isPresented: $blocking, titleVisibility: .visible) {
                Button("Block sender", role: .destructive) {
                    Task { if await model.block(photo) { dismiss() } }
                }
            } message: {
                Text("Their waiting photos are rejected, and their phone can’t send more to this event. Photos already shown stay: hide those one by one.")
            }
        }
    }

    /// The cars to choose from, and any already tagged that aren't offered (a driver who asked
    /// for no photo tags), so those can be taken off.
    private var taggable: [Entry] {
        let known = Set(cars.map(\.id))
        let others = photo.cars.filter { !known.contains($0.participantId) }.map {
            Entry(id: $0.participantId, firstName: "", lastName: "", carNumber: $0.carNumber, className: $0.className)
        }
        return others + cars
    }

    private func decision(_ title: String, _ image: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: image) }.tint(tint)
    }

    private func edit(_ status: EventPhoto.Status?) -> PhotoEdit {
        PhotoEdit.changes(to: photo, status: status, caption: caption, credit: credit, cars: tagged)
    }

    private func save(_ status: EventPhoto.Status?) {
        Task { if await model.update(photo, edit(status)) { dismiss() } }
    }
}
