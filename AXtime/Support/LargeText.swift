// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Side by side at ordinary text sizes, one under the other at the accessibility sizes, where a
/// phone's width holds a word or two and a row of columns broke names and times mid-word.
struct AdaptiveRow<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat?
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

/// A row that starts with a big car number: the number, who it is, and what goes at the end (a
/// photo, a status). At the accessibility text sizes who it is goes under the other two, with the
/// row's whole width.
struct CarNumberRow<Details: View, Trailing: View>: View {
    let number: String
    let size: CGFloat
    var minNumberWidth: CGFloat?
    var alignment: VerticalAlignment = .firstTextBaseline
    /// The end of the row at the far side, rather than right after the details.
    var spread = true
    @ViewBuilder let details: Details
    @ViewBuilder let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                // The end goes under the number when they don't fit side by side, so a time
                // never breaks in two.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        CarNumber(number, size: size)
                        Spacer(minLength: 0)
                        trailing
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        CarNumber(number, size: size)
                        trailing
                    }
                }
                details
            }
        } else {
            HStack(alignment: alignment, spacing: 12) {
                CarNumber(number, size: size).frame(minWidth: minNumberWidth, alignment: .leading)
                details
                if spread { Spacer(minLength: 0) }
                trailing
            }
        }
    }
}

/// A car number, the biggest thing in its row at every text size. It's on one line always: a
/// number broken in two reads as two cars.
struct CarNumber: View {
    let number: String
    let size: CGFloat
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1

    init(_ number: String, size: CGFloat) {
        self.number = number
        self.size = size
    }

    var body: some View {
        Text(number)
            // Only ever larger: smaller text sizes keep the number readable at arm's length.
            .font(.system(size: size * max(1, scale), weight: .heavy, design: .rounded))
            .monospacedDigit()
            // Its full size always. A scale factor here shrank some rows' numbers and not others'.
            .fixedSize()
    }
}
