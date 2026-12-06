import SwiftUI

/// One window in the switcher, drawn as it is on the tmux status line:
/// an arrow with the window's number, mark and name. A going-cold, cold
/// or compacted agent fills it with that state's colour, as its field
/// on the bar does. The selected one stands taller, in the colour the
/// bar gives the window you are in.
struct SwitcherSegmentView: View {
    let window: TmuxWindow
    /// "7" or "work:7".
    let number: String
    let isSelected: Bool

    @Environment(\.themeColors) private var theme

    var body: some View {
        HStack(spacing: 9) {
            Text(number)
                .opacity(isSelected ? 1 : 0.7)
            Text(name)
        }
        .font(Design.switcherFont)
        .bold(isSelected)
        .lineLimit(1)
        .padding(.horizontal, Design.switcherSegmentPadding)
        .frame(height: isSelected ? Design.switcherSelectedHeight : Design.switcherSegmentHeight)
        .foregroundStyle(ink)
        .background(fill, in: ChevronShape(depth: Design.switcherChevronDepth))
        .animation(.snappy(duration: 0.12), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// "✓ cache expiry": the mark and name the status line shows.
    private var name: String {
        let mark = window.agentTone.flatMap(StatusLineService.mark(for:))
        return mark.map { "\($0) \(window.displayTitle)" } ?? window.displayTitle
    }

    private var isFilled: Bool {
        isSelected || window.agentCaution != nil
    }

    /// Dark on a filled arrow, as the bar has it; a theme without its
    /// own surface keeps white on the Mac's accent.
    private var ink: AnyShapeStyle {
        guard isFilled else { return AnyShapeStyle(.primary) }
        if window.agentCaution == nil, theme.current == nil { return AnyShapeStyle(.white) }
        return AnyShapeStyle(theme.surface ?? .black)
    }

    private var fill: AnyShapeStyle {
        if let caution = window.agentCaution {
            AnyShapeStyle(theme.color(for: caution))
        } else if isSelected {
            AnyShapeStyle(theme.current ?? .accentColor)
        } else {
            theme.raised.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary.opacity(0.1))
        }
    }
}
