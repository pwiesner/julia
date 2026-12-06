import SwiftUI

/// Shared design constants so the palette reads as one surface instead of
/// a collection of ad-hoc font sizes and paddings.
enum Design {
    // MARK: Chrome

    static let windowCornerRadius: Double = 14
    static let rowCornerRadius: Double = 6
    static let chipCornerRadius: Double = 6.5
    static let previewCornerRadius: Double = 10

    /// Hairline rim that catches light at the top of the panel, fading out
    /// toward the bottom — reads as depth on any wallpaper.
    static var panelRim: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(0.28), .white.opacity(0.06)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // MARK: Type scale

    // Text styles, not point sizes, so the palette follows the user's
    // text size.
    static let searchFont = Font.title3
    static let rowTitleFont = Font.body
    static let rowSubtitleFont = Font.callout
    /// The line under a row's title, and the numbers on its right.
    static let rowDetailFont = Font.subheadline
    static let sectionHeaderFont = Font.subheadline.weight(.semibold)
    static let shortcutHintFont = Font.system(size: 10, design: .monospaced)
    static let sidebarTitleFont = Font.system(size: 13, weight: .medium)
    static let sidebarRowFont = Font.system(size: 12)
    static let sidebarDetailFont = Font.system(size: 10)

    // MARK: Metrics

    static let rowIconWidth: Double = 18
    static let rowVerticalPadding: Double = 6
    static let commandRowVerticalPadding: Double = 4
    /// How strongly a going-cold or compacted row is washed with its
    /// colour; selected, the row takes the colour in full.
    static let cautionWashOpacity: Double = 0.2
    static let rowHorizontalPadding: Double = 10

    // MARK: Switcher

    /// Monospaced because the strip is the tmux bar's own drawing, and
    /// the bar is terminal text.
    static let switcherFont = Font.system(.body, design: .monospaced)
    static let switcherSegmentHeight: Double = 40
    /// The selected arrow stands this tall, a little proud of the row.
    static let switcherSelectedHeight: Double = 48
    static let switcherSegmentPadding: Double = 26
    static let switcherChevronDepth: Double = 14
    /// Negative: each arrow's notch sits over the point before it,
    /// leaving a sliver of the surface between them.
    static let switcherSegmentOverlap: Double = -11
    static let switcherFooterHeight: Double = 18
    static let switcherRimOpacity: Double = 0.3
    static let switcherScrimOpacity: Double = 0.25
}
