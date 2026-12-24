import Foundation

/// All distances here are Quartz points, independent of backing scale, crop or JPEG size.
/// Only an exact, nearby, enabled control is eligible. Never "snap to nearest".
public enum ClickPrecision {
    public static let radius: CGFloat = 14
    public static let maxTravel: CGFloat = 54
    public static let roles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXTab"
    ]
    public struct Candidate {
        public let role: String
        public let name: String
        public let bounds: CGRect
        public let enabled: Bool

        public init(role: String, name: String, bounds: CGRect, enabled: Bool = true) {
            self.role = role
            self.name = name
            self.bounds = bounds
            self.enabled = enabled
        }
    }

    public enum Result: Equatable {
        case matched(index: Int, point: CGPoint)
        case ambiguous, mismatch, unavailable
    }

    public static func normalized(_ text: String) -> String {
        guard text.utf8.count <= 256,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !$0.properties.isWhitespace })
        else { return "" }
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive],
                                                          locale: Locale(identifier: "en_US_POSIX"))
    }

    public static func distance(_ p: CGPoint, to r: CGRect) -> CGFloat {
        hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }

    /// Wide controls need only a safe inset. A small button gets its actual
    /// center, even on a monitor where several points share a screenshot pixel.
    public static func choose(_ candidates: [Candidate], label: String, near p: CGPoint, within visible: CGRect) -> Result {
        let name = normalized(label)
        guard !name.isEmpty, visible.contains(p) else { return .unavailable }
        var found: (Int, CGPoint)?
        var conflict = false
        var occupied = false
        for (index, item) in candidates.enumerated() {
            let r = item.bounds
            guard roles.contains(item.role), r.width >= 2, r.height >= 2,
                  r.width <= 480, r.height <= 120, distance(p, to: r) <= radius else { continue }
            if r.contains(p) { occupied = true }
            guard normalized(item.name) == name else { continue }
            if !item.enabled || !visible.contains(r) {
                conflict = true
                continue
            }
            let center = CGPoint(x: r.midX, y: r.midY)
            let point: CGPoint
            if hypot(center.x - p.x, center.y - p.y) <= maxTravel {
                point = center
            } else {
                let inner = r.insetBy(dx: min(8, r.width / 3), dy: min(8, r.height / 3))
                point = CGPoint(x: min(inner.maxX, max(p.x, inner.minX)), y: min(inner.maxY, max(p.y, inner.minY)))
            }
            guard r.contains(point), hypot(point.x - p.x, point.y - p.y) <= maxTravel else {
                conflict = true
                continue
            }
            guard found == nil else { return .ambiguous }
            found = (index, point)
        }
        if conflict { return .ambiguous }
        if let (i, at) = found { return .matched(index: i, point: at) }
        return occupied ? .mismatch : .unavailable
    }
}

/// A native click is pinned to an approved screenshot pixel. Coordinates for
/// other pixels, drag endpoints and other frames are never affected.
extension Mapping {
    public var bounds: CGRect {
        CGRect(x: display.x, y: display.y, width: display.widthPt, height: display.heightPt)
    }

    public func pinned(_ point: CGPoint, x: Int, y: Int) -> Mapping? {
        guard point.x.isFinite, point.y.isFinite,
              let shot = toShot(point.x, point.y), shot.x == x, shot.y == y else { return nil }
        var result = self
        result.nativePoint = point
        return result
    }
}
