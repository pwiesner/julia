import SwiftUI

/// The arrow a window has on a powerline tmux bar: pointed on the right,
/// notched on the left so the one before it tucks in.
struct ChevronShape: Shape {
    /// How far the point reaches, and the notch cuts.
    let depth: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - depth, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX - depth, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + depth, y: rect.midY))
        path.closeSubpath()
        return path
    }
}
