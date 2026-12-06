import SwiftUI

struct PaletteView: View {
    @Bindable var viewModel: PaletteViewModel
    let onDismiss: () -> Void

    @FocusState private var isSearchFocused: Bool
    @AppStorage("isSidebarVisible") private var isSidebarVisible = false
    @AppStorage(Theme.defaultsKey) private var themeRaw = Theme.system.rawValue

    private var theme: ThemeColors {
        (Theme(rawValue: themeRaw) ?? .system).colors
    }

    var body: some View {
        VStack(spacing: 0) {
            // The keymap page documents every way out, so the search bar
            // is redundant there — and its height is what the keymap
            // needs to fit without scrolling. Collapsed rather than
            // removed: the field is the palette's keyboard-focus anchor,
            // and esc/⇧⇧ stop working without a focused view.
            searchField
                .frame(height: isShowingHelp ? 0 : nil)
                .opacity(isShowingHelp ? 0 : 1)
                .clipped()
            if !isShowingHelp {
                Divider()
            }
            HStack(spacing: 0) {
                contentArea
                // The keymap reads better full-width; nothing to preview.
                if !isShowingHelp {
                    Divider()
                    previewPane
                }
            }
            if !isShowingHelp {
                Divider()
                PaletteKeyHints(tabTarget: viewModel.browseList == .agents ? "Windows" : "Agents")
            }
        }
        .frame(width: 1100, height: 620)
        .background { quickJumpShortcuts }
        // A theme's text colours become the palette's primary and
        // secondary, so every view below keeps asking for those.
        .foregroundStyle(theme.text ?? .primary, theme.secondaryText ?? .secondary)
        .background(theme.surface.map(AnyShapeStyle.init) ?? AnyShapeStyle(.thickMaterial))
        .clipShape(.rect(cornerRadius: Design.windowCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Design.windowCornerRadius)
                .strokeBorder(theme.surface == nil ? AnyShapeStyle(Design.panelRim) : AnyShapeStyle(.separator), lineWidth: 1)
        }
        .environment(\.themeColors, theme)
        .onAppear {
            viewModel.mode = .browsing
            viewModel.browseList = viewModel.takePendingBrowseList() ?? .windows
            viewModel.searchText = ""
            viewModel.selectedIndex = 0
            viewModel.previewContent = nil
            isSearchFocused = true
            viewModel.refresh()
        }
        .task {
            // Focus requested in onAppear can race the panel becoming key
            // and silently not stick — the palette then eats keystrokes
            // instead of typing into the search field. Re-assert once the
            // window has settled; the false→true cycle forces SwiftUI to
            // re-apply focus even though the value was already true.
            try? await Task.sleep(for: .milliseconds(120))
            isSearchFocused = false
            try? await Task.sleep(for: .milliseconds(1))
            isSearchFocused = true
        }
        .onKeyPress(.tab) {
            viewModel.toggleBrowseList()
            return .handled
        }
        .onChange(of: viewModel.selectedIndex) { _, _ in
            viewModel.updatePreview()
        }
        .onChange(of: viewModel.searchText) { _, _ in
            // With the search bar collapsed on the keymap page, typing
            // must not vanish into an invisible field — it returns to
            // the windows list with the keystroke in the search bar.
            viewModel.exitHelpOnTyping()
            viewModel.selectTypedNameOnTyping()
            viewModel.updatePreview()
        }
        .onKeyPress(.escape) {
            if !viewModel.cancelChainedFlow() && !viewModel.exitOverlayList() {
                onDismiss()
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            viewModel.selectNext()
            return .handled
        }
        .onKeyPress(.upArrow) {
            viewModel.selectPrevious()
            return .handled
        }
        .onKeyPress(keys: [.return]) { press in
            // Shift-return creates a session named after the query; plain
            // return only ever selects. Creation must be unmistakable.
            let shiftHeld = press.modifiers.contains(.shift)
            Task {
                let shouldDismiss = shiftHeld
                    ? await viewModel.createSessionFromQuery()
                    : await viewModel.executeSelected()
                if shouldDismiss {
                    onDismiss()
                }
            }
            return .handled
        }
    }

    /// Invisible buttons carrying the palette's chords: cmd+1…9 activate
    /// the Nth row, cmd+shift+W wraps up the selected agent, cmd+K kills
    /// the selected window in the tidy view, cmd+P opens the selected
    /// window's pull request, and cmd+R renames the window you're in.
    private var quickJumpShortcuts: some View {
        Group {
            ForEach(1..<10, id: \.self) { number in
                Button("") {
                    quickJump(to: number - 1)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }

            Button("") {
                viewModel.wrapUpSelectedAgent()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])

            Button("") {
                viewModel.killSelectedWindow()
            }
            // Not cmd+delete: the always-focused search field claims that
            // as delete-to-beginning-of-line before the shortcut can fire.
            .keyboardShortcut("k", modifiers: .command)

            Button("") {
                viewModel.showHelp()
            }
            .keyboardShortcut("/", modifiers: .command)

            Button("") {
                if viewModel.openSelectedPullRequest() {
                    onDismiss()
                }
            }
            .keyboardShortcut("p", modifiers: .command)

            Button("") {
                viewModel.renameCurrentWindow()
            }
            .keyboardShortcut("r", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func quickJump(to index: Int) {
        guard index < viewModel.filteredItems.count else { return }
        viewModel.selectedIndex = index
        Task {
            if await viewModel.executeSelected() {
                onDismiss()
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isSidebarVisible.toggle()
                }
            } label: {
                Label("Toggle sessions sidebar", systemImage: "sidebar.left")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(isSidebarVisible ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("b", modifiers: .command)
            .help("Toggle sessions sidebar (⌘B)")

            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.tertiary)

            TextField(viewModel.placeholder, text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .font(Design.searchFont)
                .focused($isSearchFocused)
                // Double-tap shift armed: the next key picks a screen.
                // The hints double as the mode indicator. Overlaid, not
                // stacked — the chips are a hair taller than the text
                // line, and in the HStack they'd grow the whole bar and
                // nudge the palette every time the mode arms.
                .overlay(alignment: .trailing) {
                    if viewModel.isScreenSelectActive {
                        HStack(spacing: 10) {
                            screenSelectHint("w", "windows")
                            screenSelectHint("a", "agents")
                            screenSelectHint("t", "tidy")
                            screenSelectHint("/", "keymap")
                            screenSelectHint("esc", "cancel")
                        }
                        // Chips keep their intrinsic width — without this
                        // the trailing cap compresses ("esc" became "e…").
                        .fixedSize()
                        .transition(.opacity)
                    }
                }

            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // How many rows the list holds, as gaff and stagehand show.
            Text(viewModel.filteredItems.count, format: .number)
                .font(Design.rowDetailFont)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityLabel("\(viewModel.filteredItems.count) rows")
        }
        .padding(12)
    }

    private func screenSelectHint(_ key: String, _ name: String) -> some View {
        HStack(spacing: 5) {
            KeycapView(keys: key)
            Text(name)
                .font(Design.rowSubtitleFont)
                .foregroundStyle(.secondary)
        }
    }

    private var isShowingHelp: Bool {
        viewModel.mode == .browsing && viewModel.browseList == .help
    }

    private var contentArea: some View {
        HStack(spacing: 0) {
            if isSidebarVisible {
                sessionSidebar
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Divider()
            }
            commandList
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(Design.sectionHeaderFont)
            .foregroundStyle(theme.link.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }

    private var sessionSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Sessions")

            if viewModel.sessions.isEmpty {
                ContentUnavailableView(
                    "No tmux sessions",
                    systemImage: "terminal",
                    description: Text("Start tmux to see sessions here.")
                )
            } else {
                SessionListView(
                    sessions: viewModel.sessions,
                    onSelectSession: { session in
                        Task {
                            await viewModel.switchToSession(session)
                            onDismiss()
                        }
                    },
                    onSelectWindow: { session, windowIndex in
                        Task {
                            await viewModel.switchToWindow(session: session, windowIndex: windowIndex)
                            onDismiss()
                        }
                    }
                )
            }
        }
        .frame(width: 220)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.column ?? .clear)
    }

    private var commandList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header = viewModel.listHeader {
                sectionHeader(header)
            }

            if viewModel.mode == .browsing, viewModel.browseList == .help {
                HelpView()
            } else if viewModel.isAgentListEmpty {
                ContentUnavailableView(
                    "All quiet",
                    systemImage: "sparkles",
                    description: Text("No agents are working or waiting on you.")
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            // Array(): bare enumerated() in ForEach needs
                            // the macOS 26 RandomAccessCollection conformance.
                            ForEach(Array(viewModel.filteredItems.enumerated()), id: \.element.id) { index, item in
                                if let section = item.sectionTitle {
                                    sectionHeader(section)
                                }
                                CommandRowView(
                                    item: item,
                                    isSelected: viewModel.selectedIndex == index,
                                    shortcutHint: index < 9 ? "⌘\(index + 1)" : nil
                                )
                                .id(item.id)
                                .onTapGesture {
                                    viewModel.selectedIndex = index
                                    Task {
                                        // A click is deliberate; it may
                                        // activate shift-return-gated rows.
                                        let shouldDismiss = await viewModel.executeSelected(fromClick: true)
                                        if shouldDismiss {
                                            onDismiss()
                                        }
                                    }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: viewModel.selectedIndex) { _, newValue in
                        let items = viewModel.filteredItems
                        guard newValue < items.count else { return }
                        withAnimation {
                            proxy.scrollTo(items[newValue].id, anchor: .center)
                        }
                    }
                }
            }

            if let error = viewModel.errorMessage {
                errorBanner(error)
            }
        }
    }

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Preview")

            if let window = viewModel.selectedWindow, viewModel.previewContent != nil {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(window.displayTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)

                        Text(previewMeta(for: window))
                            .font(Design.rowSubtitleFont)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let pullRequest = viewModel.selectedPullRequest {
                            Text(pullRequestLabel(for: pullRequest))
                                .font(Design.rowSubtitleFont)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        HStack(spacing: 4) {
                            Circle()
                                .fill(theme.unread)
                                .frame(width: 6, height: 6)
                            Text("live")
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    }

                    if let message = window.agentAsk {
                        Text(message)
                            .font(Design.rowSubtitleFont.italic())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            Group {
                if let capture = viewModel.previewContent {
                    TerminalPreviewView(capture: capture)
                        .clipShape(.rect(cornerRadius: Design.previewCornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: Design.previewCornerRadius)
                                .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                        }
                } else {
                    Text("Select a window to preview its contents")
                        .font(Design.rowSubtitleFont)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "PR #47 · ⌘P" once the selected branch's pull request resolves;
    /// merged and closed ones are named as such so ⌘P isn't a surprise.
    private func pullRequestLabel(for pullRequest: PullRequestService.PullRequest) -> String {
        pullRequest.state == "OPEN"
            ? "PR #\(pullRequest.number) · ⌘P"
            : "PR #\(pullRequest.number) (\(pullRequest.state.lowercased())) · ⌘P"
    }

    /// "~/projects/julia · ⎇ main"-style context line for the preview.
    private func previewMeta(for window: TmuxWindow) -> String {
        var parts: [String] = []
        if let path = window.currentPath {
            let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
            let trimmedHome = home.hasSuffix("/") ? String(home.dropLast()) : home
            parts.append(path.hasPrefix(trimmedHome) ? "~" + path.dropFirst(trimmedHome.count) : path)
        }
        if let branch = window.gitBranch {
            parts.append("⎇ \(branch)")
        }
        if let description = window.gitDescription {
            parts.append(description)
        }
        return parts.joined(separator: " · ")
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11))
            Spacer()
            Button("Dismiss") {
                viewModel.errorMessage = nil
            }
            .font(.system(size: 11))
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(.orange.opacity(0.1))
    }
}

#Preview {
    PaletteView(
        viewModel: {
            let vm = PaletteViewModel()
            vm.sessions = [
                TmuxSession(
                    id: "$0",
                    name: "dev",
                    windows: [
                        TmuxWindow(id: "@0", index: 0, name: "nvim", sessionName: "dev", isActive: true),
                        TmuxWindow(id: "@1", index: 1, name: "shell", sessionName: "dev")
                    ],
                    isAttached: true
                ),
                TmuxSession(
                    id: "$1",
                    name: "work",
                    windows: [
                        TmuxWindow(id: "@3", index: 0, name: "main", sessionName: "work", isActive: true)
                    ]
                )
            ]
            return vm
        }(),
        onDismiss: {}
    )
    .padding()
}
