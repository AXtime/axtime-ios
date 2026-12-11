// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import VisionKit

/// Scans the QR code on RM's event home page (or a printed PIN card) and hands back its text.
struct QRScannerView: View {
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported {
                    if DataScannerViewController.isAvailable {
                        Scanner { text in
                            onScan(text)
                            dismiss()
                        }
                        .ignoresSafeArea()
                    } else {
                        ContentUnavailableView(
                            "Camera not allowed", systemImage: "camera",
                            description: Text("Allow the camera for AXti.me in Settings, or enter the address instead."))
                    }
                } else {
                    ContentUnavailableView(
                        "No camera scanner", systemImage: "qrcode.viewfinder",
                        description: Text("This device can’t scan codes. Enter the address instead."))
                }
            }
            .navigationTitle("Scan the server’s QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let onFound: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onFound: (String) -> Void
        private var done = false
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
