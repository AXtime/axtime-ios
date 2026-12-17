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

/// Icon and title side by side, close together. In a list row (iOS 26 and later) a plain
/// `Label` spreads its icon and title far apart, so row labels use this instead.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

extension LabelStyle where Self == TightLabelStyle {
    static var tight: TightLabelStyle { TightLabelStyle() }
}

/// A row button's label: icon and title on one line, never wrapped, and the same height as its
/// neighbours. `fill` stretches it across the space it's given.
struct ActionLabel: View {
    let title: String
    var systemImage: String?
    var fill = false

    var body: some View {
        Group {
            if let systemImage {
                Label(title, systemImage: systemImage).labelStyle(.tight)
            } else {
                Text(title)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        // Fills its space on a phone, but stops at 320 pt so a button isn't half an iPad or an
        // open iPhone Duo wide.
        .frame(maxWidth: fill ? 320 : nil, minHeight: 36)
    }
}
