import Foundation

/// What a palette row is: somewhere to go, or something to run. The
/// window list groups by it and draws commands quieter, so "New session"
/// never reads as one more place.
enum PaletteItemKind: Sendable {
    case window
    case session
    case command

    var title: String {
        switch self {
        case .window: "Windows"
        case .session: "Sessions"
        case .command: "Commands"
        }
    }
}
