// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// The camera button the role screens show when RM has entry codes.
struct ScanLabelButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Scan a car label", systemImage: "qrcode.viewfinder")
        }
        .accessibilityIdentifier("scanLabel")
    }
}

/// What the last scan found, or why it didn't.
struct ScanNoticeLabel: View {
    let notice: ScanNotice

    var body: some View {
        Label(notice.text, systemImage: notice.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(notice.ok ? .green : .orange)
            .font(.subheadline)
            .accessibilityIdentifier("scanNotice")
    }
}

extension View {
    /// The camera sheet for a car label: the code goes to `onScan`.
    func carLabelScanner(isPresented: Binding<Bool>, onScan: @escaping (String) -> Void) -> some View {
        sheet(isPresented: isPresented) {
            QRScannerView(
                title: "Scan a car label", instead: "Type the car number instead, or use a USB or Bluetooth scanner.",
                onScan: onScan)
        }
    }
}
