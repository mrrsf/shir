import SwiftUI

/// Material 3 "expressive" shapes used by the original app's speed dial (cookie, flower, clover, rounded square).
struct WavyCircle: Shape {
    var lobes: Int = 12        // number of bumps
    var depth: CGFloat = 0.06  // bump size as a fraction of the radius
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        var p = Path()
        let steps = 360
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let rr = r * (1 - depth) + r * depth * CGFloat(cos(Double(lobes) * a))
            let pt = CGPoint(x: c.x + rr * CGFloat(cos(a)), y: c.y + rr * CGFloat(sin(a)))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath()
        return p
    }
}

enum TileShape: CaseIterable {
    case square, cookie, flower, clover, pill
    func shape() -> AnyShape {
        switch self {
        case .square: return AnyShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        case .cookie: return AnyShape(WavyCircle(lobes: 9, depth: 0.07))
        case .flower: return AnyShape(WavyCircle(lobes: 6, depth: 0.13))
        case .clover: return AnyShape(WavyCircle(lobes: 4, depth: 0.16))
        case .pill: return AnyShape(RoundedRectangle(cornerRadius: 46, style: .continuous))
        }
    }
    /// A stable, varied shape per item (like the original's mixed grid).
    static func `for`(_ id: String, index: Int) -> TileShape {
        let pattern: [TileShape] = [.square, .cookie, .square, .flower, .square, .clover, .cookie, .square, .flower]
        return pattern[index % pattern.count]
    }
}
