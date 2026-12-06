import Foundation

/// The colours julia draws with, chosen in Settings. System keeps the
/// Mac's own, so a theme is something you pick, never something you get.
/// Light or dark is a separate choice (`PaletteAppearance`); a theme has
/// both.
enum Theme: String, CaseIterable, Identifiable, Sendable {
    case system
    /// Arctic Ice Studio's Nord, with the same roles and values as gaff
    /// and stagehand, and the same state colours as julia's tmux status
    /// line.
    case nord

    static let defaultsKey = "theme"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .nord: "Nord"
        }
    }
}
