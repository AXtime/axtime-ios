// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Live or reconnecting, and how many changes are waiting to send.
struct LiveBadge: View {
    let isLive: Bool
    let waiting: Int

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isLive ? .green : .orange)
                .frame(width: 10, height: 10)
            Text(isLive ? "Live" : "Reconnecting…")
                .font(.subheadline)
            if waiting > 0 {
                Text("\(waiting) waiting")
                    .font(.caption.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.2), in: .capsule)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Color {
    /// A colour from RM's "#rrggbb" run group colours; clear when it can't be read.
    init(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            self = .clear
            return
        }
        self.init(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255)
    }
}
