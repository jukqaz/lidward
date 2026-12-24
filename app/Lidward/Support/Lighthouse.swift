import SwiftUI

/// The mark of Lidward: a roof, a lamp room, a gallery and a tower with a
/// slanted stripe. The menu bar and the app icon draw these same paths, on a
/// grid of 18 whose lines fall on whole pixels at 2x.
enum Lighthouse {
    static let grid: CGFloat = 18
    /// The tower alone. Light goes to its right.
    static let tower = CGRect(x: 0.5, y: 1, width: 8, height: 16)
    /// The middle of the lamp.
    static let light = CGPoint(x: 4.5, y: 5.5)

    static let roof = polygon([(1.4, 4), (4.5, 0.75), (7.6, 4)], round: 0.42)
    static let lamp = Path(CGRect(x: 2.5, y: 4, width: 4, height: 3))
    static let gallery = Path(roundedRect: CGRect(x: 1, y: 7, width: 7, height: 1.5), cornerRadius: 0.45)
    private static let wall = polygon([(2, 7.9), (7, 7.9), (8.5, 17), (0.5, 17)], round: 0.5)
        .subtracting(Path(CGRect(x: 0, y: 0, width: 9, height: 8.5)))

    /// Solid while it is lit.
    static let lit = roof.union(lamp).union(gallery).union(striped([12.8], gap: 1.7))
    /// Only lines while it isn't, and nothing in the lamp room.
    static let unlit = [2.5, 5.5].reduce(
        roof.union(gallery).union(
            wall.subtracting(polygon([(3.15, 6), (5.85, 6), (6.85, 15.5), (2.15, 15.5)], round: 0.2)))
    ) { $0.union(Path(CGRect(x: $1, y: 4, width: 1, height: 3))) }
    static let rays = [-20.0, 0, 20].map { angle in
        polygon([(4.6, -0.55), (12.4, -0.95), (12.4, 0.95), (4.6, 0.55)], round: 0.5)
            .applying(.init(translationX: light.x, y: light.y).rotated(by: angle * .pi / 180))
    }

    /// The wall with slanted gaps at these heights.
    static func striped(_ heights: [CGFloat], gap: CGFloat) -> Path {
        heights.reduce(wall) { wall, y in
            wall.subtracting(
                polygon(
                    [
                        (-1, y + 2.6 - gap / 2), (10, y - 2.6 - gap / 2), (10, y - 2.6 + gap / 2),
                        (-1, y + 2.6 + gap / 2),
                    ],
                    round: 0))
        }
    }

    private static func polygon(_ corners: [(CGFloat, CGFloat)], round: CGFloat) -> Path {
        let p = corners.map { CGPoint(x: $0.0, y: $0.1) }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (p[p.count - 1].x + p[0].x) / 2, y: (p[p.count - 1].y + p[0].y) / 2))
        for i in p.indices { path.addArc(tangent1End: p[i], tangent2End: p[(i + 1) % p.count], radius: round) }
        path.closeSubpath()
        return Path(path)
    }
}
