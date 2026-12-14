// SPDX-License-Identifier: MPL-2.0
import AVFoundation
import PhotosUI
import SwiftUI

enum PhotoSource: Equatable { case camera, library }

extension View {
    /// Opens the camera or the photo library when `source` is set, and hands over the photo.
    /// Without a camera (the simulator) "camera" opens the library too.
    func photoCapture(source: Binding<PhotoSource?>, onPhoto: @escaping (PickedPhoto) -> Void) -> some View {
        modifier(PhotoCapture(source: source, onPhoto: onPhoto))
    }
}

private struct PhotoCapture: ViewModifier {
    @Binding var source: PhotoSource?
    let onPhoto: (PickedPhoto) -> Void
    @State private var camera = false
    @State private var library = false
    @State private var notAllowed = false
    @State private var unreadable = false
    @State private var picked: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .onChange(of: source, initial: true) { _, new in if let new { open(new) } }
            .fullScreenCover(isPresented: $camera, onDismiss: { source = nil }) {
                CameraView { image in onPhoto(.camera(image, takenAt: Date())) }
                    .ignoresSafeArea()
            }
            // `.compatible` would turn HEIC into a JPEG first; the copies are made from the real file.
            .photosPicker(isPresented: $library, selection: $picked, matching: .images, preferredItemEncoding: .current)
            .onChange(of: library) { _, showing in if !showing, picked == nil { source = nil } }
            .onChange(of: picked) { _, item in
                guard let item else { return }
                // Kept as a value: `source` goes back to nil before the file has loaded, so the
                // next photo can be taken meanwhile.
                let onPhoto = onPhoto
                picked = nil
                source = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        onPhoto(.library(data))
                    } else {
                        unreadable = true
                    }
                }
            }
            .alert("Camera not allowed", isPresented: $notAllowed) {
                Button("Choose from library") { library = true }
                Button("Cancel", role: .cancel) { source = nil }
            } message: {
                Text("Allow the camera for AXti.me in Settings, or pick a photo instead.")
            }
            .alert("Photo not available", isPresented: $unreadable) {
                Button("OK") {}
            } message: {
                Text("That photo isn’t on this device. Pick another, or take a new one.")
            }
    }

    private func open(_ source: PhotoSource) {
        guard source == .camera, UIImagePickerController.isSourceTypeAvailable(.camera) else {
            library = true
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: notAllowed = true
        default: camera = true
        }
    }
}

/// The system camera: take, retake, use.
private struct CameraView: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(view: self) }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let view: CameraView
        init(view: CameraView) { self.view = view }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage { view.onImage(image) }
            view.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { view.dismiss() }
    }
}
