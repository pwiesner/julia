import SwiftUI

/// The line under the switcher's strip: where the selected window
/// lives, what its agent is doing, and the agent's question or task.
/// The arrows above only have room for a name.
struct SwitcherFooterView: View {
    let window: TmuxWindow

    @Environment(\.themeColors) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if let place {
                Text(place)
                    .foregroundStyle(.secondary)
            }
            if let status {
                Text(status)
                    .foregroundStyle(statusStyle)
            }
            if let detail {
                Text(detail)
                    .italic()
                    .foregroundStyle(.secondary)
            }
        }
        .font(Design.rowDetailFont)
        .lineLimit(1)
    }

    /// "julia · ⎇ main": the folder and branch.
    private var place: String? {
        let parts = [window.projectName ?? window.locationLabel, window.gitBranch.map { "⎇ \($0)" }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The agent's state, or for a window without one, what is running.
    private var status: String? {
        window.agentStatusText ?? window.commandLabel
    }

    private var detail: String? {
        window.agentAsk ?? window.titleTask ?? window.agentTask
    }

    private var statusStyle: AnyShapeStyle {
        window.agentTone.flatMap(theme.color(for:)).map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary)
    }
}
