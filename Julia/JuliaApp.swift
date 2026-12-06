import SwiftUI

@main
struct JuliaApp: App {
    @State private var viewModel: PaletteViewModel
    @State private var visitIngest: VisitIngestService
    @State private var paletteController = PaletteWindowController()
    @State private var hotkeyService: HotkeyService
    @State private var agentMonitor: AgentMonitorService
    @State private var switcher: SwitcherController
    @State private var notificationService = NotificationService()

    @Environment(\.openSettings) private var openSettings

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(
                monitor: agentMonitor,
                onShowPalette: showPalette,
                onJumpToAgent: jumpToWaitingAgent,
                onShowKeymap: showKeymap,
                onOpenSettings: openSettingsInFront,
                onQuit: { NSApp.terminate(nil) }
            )
        } label: {
            MenuBarLabel(monitor: agentMonitor)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(hotkeyService: hotkeyService)
        }
    }

    init() {
        // One shared visit history: the palette records julia's own
        // jumps into it, the ingest service records native switches.
        let visitHistory = VisitHistoryService()
        _viewModel = State(initialValue: PaletteViewModel(visitHistory: visitHistory))
        _visitIngest = State(initialValue: VisitIngestService(history: visitHistory))
        // The monitor shares it too: the switcher and the jump key's way
        // back both go by where the user was last.
        let hotkeys = HotkeyService()
        let monitor = AgentMonitorService(visitHistory: visitHistory)
        _hotkeyService = State(initialValue: hotkeys)
        _agentMonitor = State(initialValue: monitor)
        _switcher = State(initialValue: SwitcherController(monitor: monitor, hotkeys: hotkeys))
        setupHotkey()
    }

    private func setupHotkey() {
        Task { @MainActor in
            paletteController.onHide = { [viewModel, agentMonitor] in
                viewModel.stopPreview()
                viewModel.paletteDidHide()
                agentMonitor.paletteDidHide()
            }
            hotkeyService.register(.togglePalette, hotkey: .savedPalette) { [self] in
                togglePalette()
            }
            hotkeyService.register(.jumpToAgent, hotkey: .savedJumpToAgent) { [self] in
                jumpToWaitingAgent()
            }
            let switcherHotkey = Hotkey.savedSwitcher
            hotkeyService.register(.switcher, hotkey: switcherHotkey) { [switcher] in
                switcher.step(reverse: false)
            }
            hotkeyService.register(.switcherBack, hotkey: switcherHotkey.shifted) { [switcher] in
                switcher.step(reverse: true)
            }
            hotkeyService.register(.switcherCancel, hotkey: nil) { [switcher] in
                switcher.cancel()
            }
            switcher.onBegin = { [paletteController] in
                paletteController.hide()
            }
            notificationService.onJump = { [agentMonitor] sessionName, windowIndex in
                agentMonitor.jump(toSession: sessionName, windowIndex: windowIndex)
            }
            notificationService.activate()
            agentMonitor.notifications = notificationService
            agentMonitor.start()
            // Which window is current decides what counts as seen; a
            // native switch must not wait for the 30s scan to show.
            visitIngest.onSwitch = { [agentMonitor] in
                agentMonitor.rescan()
            }
            visitIngest.start()
        }
    }

    private func jumpToWaitingAgent() {
        paletteController.hide()
        agentMonitor.jumpToNext()
    }

    private func showPalette() {
        let paletteView = PaletteView(
            viewModel: viewModel,
            onDismiss: { paletteController.hide() }
        )
        paletteController.show(content: paletteView)
        agentMonitor.paletteDidShow()
        // A tmux server replaced while julia stayed running took the
        // visit hooks with it; catch that here rather than only at launch.
        visitIngest.reassertHooks()
    }

    /// Opens the palette directly on the keymap page — the menu bar path
    /// for someone who doesn't yet know any chords, ⌘/ included.
    private func showKeymap() {
        viewModel.pendingBrowseList = .help
        showPalette()
    }

    private func togglePalette() {
        if paletteController.isVisible {
            paletteController.hide()
        } else {
            showPalette()
        }
    }

    /// The palette floats above normal windows, so it must go away before
    /// the settings window can be seen. As an LSUIElement app we're never
    /// active either, so activate explicitly or settings opens behind the
    /// frontmost app.
    private func openSettingsInFront() {
        paletteController.hide()
        NSApp.activate(ignoringOtherApps: true)
        let wasAlreadyOpen = settingsWindow?.isVisible == true
        openSettings()

        // macOS restores the frame saved by older, smaller layouts, so a
        // grown window ends up hugging the dock. Center fresh opens; an
        // already-open window keeps wherever the user put it.
        guard !wasAlreadyOpen else { return }
        Task { @MainActor in
            for _ in 0..<10 {
                if let window = settingsWindow {
                    window.center()
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private var settingsWindow: NSWindow? {
        NSApp.windows.first {
            $0.identifier?.rawValue.contains("Settings") == true || $0.title == "Julia Settings"
        }
    }
}

struct MenuBarView: View {
    let monitor: AgentMonitorService
    let onShowPalette: () -> Void
    let onJumpToAgent: () -> Void
    let onShowKeymap: () -> Void
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    var body: some View {
        Button("Show Palette") {
            onShowPalette()
        }
        .keyboardShortcut(Hotkey.savedPalette.keyboardShortcut)

        Button("Jump to Waiting Agent, or Back") {
            onJumpToAgent()
        }
        .keyboardShortcut(Hotkey.savedJumpToAgent.keyboardShortcut)

        // The badge says how many need you; this says who and what for,
        // one click from being there — triage without the palette.
        if !monitor.waitingWindows.isEmpty {
            Divider()
            Section("Needs you") {
                ForEach(monitor.waitingWindows) { window in
                    Button {
                        monitor.jump(toSession: window.sessionName, windowIndex: window.index)
                    } label: {
                        Label(
                            Self.menuTitle(for: window),
                            systemImage: window.agentGlyph ?? "bubble.left.fill"
                        )
                    }
                }
            }
        }

        Divider()

        // The keymap teaches every chord, but its own chord has to be
        // learnable somewhere chord-free: here.
        Button("Keyboard Shortcuts") {
            onShowKeymap()
        }
        .keyboardShortcut("/")

        Button("Settings...") {
            onOpenSettings()
        }
        .keyboardShortcut(",")

        Divider()

        Button("Quit Julia") {
            onQuit()
        }
        .keyboardShortcut("q")
    }

    /// Menu items get one modest line: where the agent is, then a short
    /// slice of its task, which is what tells same-project agents apart.
    private static func menuTitle(for window: TmuxWindow) -> String {
        let place = "\(window.sessionName):\(window.index) \(window.displayTitle)"
        guard var task = window.agentTask ?? window.titleTask else { return place }
        if task.count > 40 {
            task = task.prefix(40).trimmingCharacters(in: .whitespaces) + "…"
        }
        return "\(place) — “\(task)”"
    }
}

