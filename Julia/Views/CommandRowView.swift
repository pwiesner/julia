import SwiftUI

/// One palette row, in the shape of gaff's and stagehand's Go to rows:
/// a state icon, the title with its context beside it, one detail line,
/// and quiet numbers on the right. A going-cold or compacted agent
/// washes the whole row in that state's colour, the same field colour
/// its window has on the tmux status line.
struct CommandRowView: View {
    let item: PaletteItem
    let isSelected: Bool
    var shortcutHint: String? = nil

    @State private var isHovered = false
    @Environment(\.themeColors) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: item.icon)
                .foregroundStyle(isCommand && !isSelected ? titleStyle : iconStyle)
                .frame(width: Design.rowIconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.title)
                        .font(Design.rowTitleFont)
                        .foregroundStyle(titleStyle)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let accessory = item.titleAccessory {
                        Text(accessory)
                            .font(Design.rowSubtitleFont)
                            .foregroundStyle(quietStyle)
                            .lineLimit(1)
                    }
                }

                if let subtitle = item.subtitle, !isCommand {
                    Text(subtitle)
                        .font(Design.rowDetailFont)
                        .foregroundStyle(quietStyle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let detail = item.detail {
                    Text(detail.text)
                        .font(detail.kind == .task ? Design.rowDetailFont.italic() : Design.rowDetailFont)
                        .foregroundStyle(detailStyle(for: detail.kind))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 10)

            if let trailing {
                Text(trailing)
                    .font(isCommand ? Design.rowDetailFont.monospaced() : Design.rowDetailFont)
                    .monospacedDigit()
                    .foregroundStyle(quietStyle)
                    .lineLimit(1)
                    .fixedSize()
            }

            if let shortcutHint {
                Text(shortcutHint)
                    .font(Design.shortcutHintFont)
                    .foregroundStyle(isSelected ? AnyShapeStyle(selectedInk.opacity(0.6)) : AnyShapeStyle(.tertiary))
            }
        }
        .padding(.horizontal, Design.rowHorizontalPadding)
        .padding(.vertical, isCommand ? Design.commandRowVerticalPadding : Design.rowVerticalPadding)
        .foregroundStyle(isSelected ? AnyShapeStyle(selectedInk) : AnyShapeStyle(.primary))
        .background(rowFill, in: .rect(cornerRadius: Design.rowCornerRadius))
        .opacity(item.isStale && !isSelected && !isHovered ? 0.5 : 1)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityValue(cautionLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// A command is one short line in the link colour, so it never
    /// reads as a place to go: places are white, verbs are blue.
    private var isCommand: Bool {
        item.kind == .command
    }

    private var titleStyle: AnyShapeStyle {
        if isSelected {
            AnyShapeStyle(selectedInk)
        } else if isCommand {
            theme.link.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary)
        } else {
            AnyShapeStyle(.primary)
        }
    }

    /// "2m · 212K ctx": recency and context size on one line. A command
    /// shows what to type for it there instead.
    private var trailing: String? {
        if isCommand { return item.subtitle }
        let parts = [item.trailingPrimary, item.trailingSecondary].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The wash is colour alone on screen; VoiceOver gets the words.
    private var cautionLabel: String {
        switch item.caution {
        case .goingCold: "Prompt cache about to go cold"
        case .cold: "Prompt cache cold, reply re-caches the conversation"
        case .compacted: "Compacted since your last prompt"
        case nil: ""
        }
    }

    private var quietStyle: AnyShapeStyle {
        isSelected ? AnyShapeStyle(selectedInk.opacity(0.85)) : AnyShapeStyle(.secondary)
    }

    /// Text on the selected row: white on the accent, dark on a caution
    /// colour, which is too light to carry white.
    private var selectedInk: Color {
        item.caution == nil ? .white : (theme.surface ?? .black)
    }

    /// An ask takes the ask colour, so the question reads as the reason
    /// the row is there. Tasks and plumbing stay quiet.
    private func detailStyle(for kind: PaletteItem.Detail.Kind) -> AnyShapeStyle {
        switch kind {
        case .ask: isSelected ? AnyShapeStyle(selectedInk) : AnyShapeStyle(theme.ask)
        case .task, .plain: quietStyle
        }
    }

    private var iconStyle: AnyShapeStyle {
        if isSelected {
            AnyShapeStyle(selectedInk)
        } else if let color = item.tone.flatMap(theme.color(for:)) {
            AnyShapeStyle(color)
        } else {
            AnyShapeStyle(.secondary)
        }
    }

    private var rowFill: AnyShapeStyle {
        if isSelected, let caution = item.caution {
            // Selected, the wash goes solid: the same field colour the
            // window has on the tmux status line.
            AnyShapeStyle(theme.color(for: caution))
        } else if isSelected {
            AnyShapeStyle(theme.accent ?? .accentColor)
        } else if let caution = item.caution {
            AnyShapeStyle(theme.color(for: caution).opacity(Design.cautionWashOpacity))
        } else if isHovered {
            AnyShapeStyle(.primary.opacity(0.05))
        } else {
            AnyShapeStyle(.clear)
        }
    }
}

#Preview {
    VStack(spacing: 4) {
        CommandRowView(
            item: PaletteItem(
                title: "dev",
                subtitle: "Session with 3 windows",
                icon: "terminal",
                action: .switchSession("dev")
            ),
            isSelected: false,
            shortcutHint: "⌘1"
        )
        CommandRowView(
            item: PaletteItem(
                title: "work",
                subtitle: "Session with 2 windows",
                icon: "terminal",
                action: .switchSession("work")
            ),
            isSelected: true,
            shortcutHint: "⌘2"
        )
        CommandRowView(
            item: PaletteItem(
                title: "New session",
                subtitle: nil,
                icon: "plus.circle",
                action: .command(.newSession)
            ),
            isSelected: false
        )
    }
    .padding()
    .frame(width: 400)
    .background(.regularMaterial)
}
