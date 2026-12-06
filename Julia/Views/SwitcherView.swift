import SwiftUI

/// The strip shown while the switcher's modifier is held: the tmux
/// status line's own arrows, lifted off the bar and put in the order the
/// windows were last used. A window looks here as it does down there,
/// so there is nothing new to read.
struct SwitcherView: View {
    let state: SwitcherState

    @AppStorage(Theme.defaultsKey) private var themeRaw = Theme.system.rawValue

    private var theme: ThemeColors {
        (Theme(rawValue: themeRaw) ?? .system).colors
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Each arrow's notch tucks over the point before it.
            HStack(spacing: Design.switcherSegmentOverlap) {
                ForEach(state.windows) { window in
                    SwitcherSegmentView(
                        window: window,
                        number: state.number(for: window),
                        isSelected: window.id == state.selected?.id
                    )
                }
            }
            // The tallest arrow's height at all times, so the strip
            // doesn't breathe as the selection moves.
            .frame(height: Design.switcherSelectedHeight)

            // Laid over a fixed line so a long task can't widen the
            // strip; the arrows alone decide how wide it is.
            Color.clear
                .frame(height: Design.switcherFooterHeight)
                .overlay(alignment: .leading) {
                    if let selected = state.selected {
                        SwitcherFooterView(window: selected)
                    }
                }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .foregroundStyle(theme.text ?? .primary, theme.secondaryText ?? .secondary)
        .background(theme.surface.map(AnyShapeStyle.init) ?? AnyShapeStyle(.thickMaterial))
        .clipShape(.rect(cornerRadius: Design.windowCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Design.windowCornerRadius)
                // Brighter than a separator: over a terminal in the
                // same theme the surface is the terminal's own colour,
                // and the rim is all that says where the strip ends.
                .strokeBorder(.primary.opacity(Design.switcherRimOpacity), lineWidth: 1)
        }
        // The panel behind is the whole screen and clear, so the strip
        // casts its own shadow and may shrink names to fit a small one.
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Dims the screen a little for as long as the strip is up, for
        // the same reason as the rim.
        .background(.black.opacity(Design.switcherScrimOpacity))
        .environment(\.themeColors, theme)
    }
}
