import SwiftUI

/// What a theme colours, by role. Views ask for a role (the selection,
/// an agent that asked) and never name a hue, so a theme is one value
/// here.
struct ThemeColors: Sendable {
    /// The selected row; nil keeps the Mac's accent colour.
    let accent: Color?
    /// Behind the list and preview; nil keeps the palette's glass.
    let surface: Color?
    /// Behind the sessions sidebar, a step from the surface so the two
    /// still read apart; nil keeps the glass.
    let column: Color?
    /// A step up from the surface; nil keeps the system's faint fill.
    let raised: Color?
    /// Titles and names; nil keeps the system's primary text.
    let text: Color?
    /// Detail lines, times, counts; nil keeps the system's secondary.
    let secondaryText: Color?
    /// Section headings and branches; nil keeps them secondary.
    let link: Color?
    /// The window you are in on the tmux status line, and so the one
    /// the switcher would land on; nil keeps the Mac's accent colour.
    let current: Color?

    let working: Color
    let ask: Color
    let unread: Color
    let permission: Color
    let goingCold: Color
    /// Cold with a costly re-cache: the warning colour, since a reply
    /// costs money.
    let cold: Color
    /// Compacted: deliberately calm. It can't be undone, only known.
    let compacted: Color

    static let system = ThemeColors(
        accent: nil,
        surface: nil,
        column: nil,
        raised: nil,
        text: nil,
        secondaryText: nil,
        link: nil,
        current: nil,
        working: .orange,
        ask: .blue,
        unread: .green,
        permission: .red,
        goingCold: .purple,
        cold: .brown,
        compacted: .gray
    )

    static let nord = ThemeColors(
        accent: Color(.nordAccent),
        surface: Color(.nordSurface),
        column: Color(.nordColumn),
        raised: Color(.nordRaised),
        text: Color(.nordText),
        secondaryText: Color(.nordSecondaryText),
        link: Color(.nordLink),
        current: Color(.nordAsk),
        working: Color(.nordWorking),
        ask: Color(.nordAsk),
        unread: Color(.nordUnread),
        permission: Color(.nordPermission),
        goingCold: Color(.nordGoingCold),
        cold: Color(.nordCold),
        compacted: Color(.nordCompacted)
    )

    /// Nil for an agent at rest: it takes the row's secondary text.
    func color(for tone: AgentTone) -> Color? {
        switch tone {
        case .working: working
        case .ask: ask
        case .unread: unread
        case .permission: permission
        case .idle: nil
        }
    }

    func color(for caution: AgentCaution) -> Color {
        switch caution {
        case .goingCold: goingCold
        case .cold: cold
        case .compacted: compacted
        }
    }
}

extension Theme {
    var colors: ThemeColors {
        switch self {
        case .system: .system
        case .nord: .nord
        }
    }
}

extension EnvironmentValues {
    @Entry var themeColors = ThemeColors.system
}
