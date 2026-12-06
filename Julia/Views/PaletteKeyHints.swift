import SwiftUI

/// The palette's everyday keys, always on screen under the list. The
/// full keymap stays one chord away.
struct PaletteKeyHints: View {
    /// What Tab flips to from the list on screen.
    let tabTarget: String

    var body: some View {
        HStack(spacing: 20) {
            Text("↩ Go")
            Text("⇥ \(tabTarget)")
            Text("⌘1–9 Jump to row")
            Text("⌘R Rename")
            Text("⌘P Pull request")
            Text("⌘/ All keys")
            Text("esc Close")
            Spacer()
        }
        .font(Design.rowDetailFont)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
