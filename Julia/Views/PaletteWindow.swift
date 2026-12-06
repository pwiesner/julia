import AppKit
import SwiftUI

/// NSPanel refuses key status by default for borderless-style panels;
/// a command palette must accept it so the search field gets keystrokes
/// while the previously active app keeps focus (.nonactivatingPanel).
private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class PaletteWindowController {
    /// Runs on every hide, whatever triggered it (escape, selection,
    /// click-outside, hotkey toggle) — the palette's teardown choke point.
    var onHide: (() -> Void)?

    private var panel: NSPanel?
    private var hostingView: NSHostingView<AnyView>?
    private nonisolated(unsafe) var clickMonitor: Any?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func show<Content: View>(content: Content) {
        if panel == nil {
            createPanel()
        }

        guard let panel else { return }

        // Applied on every show so a change in Settings takes effect on
        // the next open without a restart.
        panel.appearance = PaletteAppearance.saved.nsAppearance

        let hostingView = NSHostingView(rootView: AnyView(content))
        hostingView.frame = panel.contentView?.bounds ?? .zero
        hostingView.autoresizingMask = [.width, .height]
        // The panel is titled (it needs to be, to take key status) with a
        // full-size content view, so the hidden title bar still counts as
        // a safe area. Left in, it shortens the room the palette is laid
        // out in and the bottom of it falls off the panel.
        hostingView.safeAreaRegions = []

        panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
        panel.contentView?.addSubview(hostingView)
        self.hostingView = hostingView

        positionPanel()
        // No NSApp.activate(): the nonactivating panel takes key status
        // while the terminal stays the active app, so dismissing the
        // palette leaves keyboard focus exactly where it was.
        panel.makeKeyAndOrderFront(nil)
        // With the app inactive, the first makeKey can lose a race with the
        // window server, leaving the panel visible but ignoring keyboard
        // input until clicked. Re-assert on the next runloop tick.
        Task { @MainActor in
            if panel.isVisible, !panel.isKeyWindow {
                panel.makeKey()
            }
        }

        setupClickOutsideMonitor()
    }

    func hide() {
        rememberPosition()
        panel?.orderOut(nil)
        removeClickOutsideMonitor()
        onHide?()
        // If something did activate us (e.g. opening via the menu bar),
        // step aside so focus returns to the previous app.
        if NSApp.isActive {
            NSApp.hide(nil)
        }
    }

    func toggle<Content: View>(content: Content) {
        if isVisible {
            hide()
        } else {
            show(content: content)
        }
    }

    private func createPanel() {
        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 620),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true

        // Make it behave like a command palette
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false

        self.panel = panel
    }

    private func positionPanel() {
        // The screen the pointer is on, not NSScreen.main — with a laptop
        // beside an external display, the palette should appear where the
        // user is actually working.
        let mouse = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
        guard let panel,
              let screen = activeScreen ?? NSScreen.main else { return }

        let screenFrame = screen.visibleFrame
        let panelSize = panel.frame.size
        let slackX = screenFrame.width - panelSize.width
        let slackY = screenFrame.height - panelSize.height

        // Where the user last dragged it. Until they have, centered a
        // quarter of the screen above the middle.
        let saved = UserDefaults.standard.array(forKey: Self.positionKey) as? [Double]
        if let saved, saved.count == 2 {
            panel.setFrameOrigin(NSPoint(
                x: screenFrame.minX + slackX * saved[0],
                y: screenFrame.minY + slackY * saved[1]
            ))
        } else {
            panel.setFrameOrigin(NSPoint(
                x: screenFrame.midX - panelSize.width / 2,
                y: screenFrame.midY + screenFrame.height / 4 - panelSize.height / 2
            ))
        }
    }

    private static let positionKey = "palettePosition"

    /// Saves where the palette sits so the next open puts it back there.
    /// Stored as a fraction of the screen's spare room, not as points,
    /// so the same spot carries over to a screen of another size.
    private func rememberPosition() {
        guard let panel, panel.isVisible, let screen = panel.screen else { return }
        let screenFrame = screen.visibleFrame
        let slackX = screenFrame.width - panel.frame.width
        let slackY = screenFrame.height - panel.frame.height
        guard slackX > 0, slackY > 0 else { return }

        let fractionX = (panel.frame.minX - screenFrame.minX) / slackX
        let fractionY = (panel.frame.minY - screenFrame.minY) / slackY
        UserDefaults.standard.set(
            [min(max(fractionX, 0), 1), min(max(fractionY, 0), 1)],
            forKey: Self.positionKey
        )
    }

    private func setupClickOutsideMonitor() {
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self,
                  let panel = self.panel,
                  panel.isVisible else { return }

            let windowFrame = panel.frame

            // Convert to screen coordinates if needed
            if !windowFrame.contains(NSEvent.mouseLocation) {
                Task { @MainActor in
                    self.hide()
                }
            }
        }
    }

    private func removeClickOutsideMonitor() {
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
    }

    deinit {
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}
