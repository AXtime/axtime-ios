// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import VisionKit

/// Scans one QR code and hands back its text: RM's event home page (or a printed PIN card) on
/// the connect screen, a car label on the role screens. The camera needs a real device: the
/// simulator shows the "No camera scanner" message.
struct QRScannerView: View {
    var title = "Scan the server’s QR code"
    /// What to do instead, for the messages when the camera can't be used.
    var instead = "Enter the address instead."
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported {
                    if DataScannerViewController.isAvailable {
                        Scanner(active: scenePhase == .active) { text in
                            onScan(text)
                            dismiss()
                        }
                        .ignoresSafeArea()
                    } else {
                        ContentUnavailableView(
                            "Camera not allowed", systemImage: "camera",
                            description: Text("Allow the camera for AXti.me in Settings. \(instead)"))
                    }
                } else {
                    ContentUnavailableView(
                        "No camera scanner", systemImage: "qrcode.viewfinder",
                        description: Text("This device can’t scan codes. \(instead)"))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    /// The app is in front. Coming back to it, the camera may have stopped (the phone locked,
    /// or an iPhone Duo folded or unfolded), so the scanner starts again.
    let active: Bool
    let onFound: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        if active, !context.coordinator.done, !controller.isScanning { try? controller.startScanning() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onFound: (String) -> Void
        private(set) var done = false
        init(onFound: @escaping (String) -> Void) { self.onFound = onFound }

        func dataScanner(
            _ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            for case .barcode(let code) in items {
                guard !done, let text = code.payloadStringValue else { continue }
                done = true
                scanner.stopScanning()
                onFound(text)
            }
        }
    }
}
