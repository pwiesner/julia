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
    // text size the way gaff's and stagehand's do.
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
    /// How strongly a going-cold or compacted row is washed with its
    /// colour, and the outline that replaces the wash on the selected row.
    static let cautionWashOpacity: Double = 0.2
    static let cautionOutlineWidth: Double = 2
    static let rowHorizontalPadding: Double = 10
}
