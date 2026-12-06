import AppKit
import SwiftUI

/// The switcher's strip: a borderless panel that never takes focus or
/// clicks. The keys that drive it are global hotkeys, so the terminal
/// stays the key window throughout.
@MainActor
final class SwitcherWindowController {
    private var panel: NSPanel?

    func show(state: SwitcherState) {
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.appearance = PaletteAppearance.saved.nsAppearance

        panel.contentView = NSHostingView(rootView: SwitcherView(state: state))

        // The panel covers the screen the pointer is on (the palette's
        // rule) and the strip centers itself inside. The strip's width
        // changes as the selection moves, and a clear panel that never
        // resizes is steadier than one chasing it.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrame(frame, display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // The strip draws its own; a window shadow would outline the
        // whole clear panel.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        return panel
    }
}
