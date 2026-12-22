/// A rectangle in top-left-origin screen coordinates (the coordinate space the
/// macOS Accessibility API uses). Kept independent of CoreGraphics so the core
/// engine is portable and trivially testable.
public struct Rect: Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let zero = Rect(x: 0, y: 0, width: 0, height: 0)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var area: Double { max(0, width) * max(0, height) }

    /// Shrinks the rect by `amount` on every side. Never produces negative sizes.
    public func inset(by amount: Double) -> Rect {
        let d = min(amount, max(0, min(width, height)) / 4)
        return Rect(x: x + d, y: y + d, width: max(0, width - 2 * d), height: max(0, height - 2 * d))
    }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= minX && px < maxX && py >= minY && py < maxY
    }

    public func intersection(_ other: Rect) -> Rect {
        let x0 = max(minX, other.minX)
        let y0 = max(minY, other.minY)
        let x1 = min(maxX, other.maxX)
        let y1 = min(maxY, other.maxY)
        if x1 <= x0 || y1 <= y0 { return .zero }
        return Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Rounds to whole points so windows land on pixel boundaries.
    public var integral: Rect {
        let x0 = x.rounded(), y0 = y.rounded()
        return Rect(x: x0, y: y0, width: (maxX).rounded() - x0, height: (maxY).rounded() - y0)
    }

    /// True when every edge is within `tolerance` points of `other`.
    public func isClose(to other: Rect, tolerance: Double = 2) -> Bool {
        abs(x - other.x) <= tolerance && abs(y - other.y) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }

    /// Splits horizontally (side by side). `ratio` is the share of the left part.
    public func splitColumns(ratio: Double, gap: Double) -> (Rect, Rect) {
        let r = ratio.clamped(to: 0.05...0.95), gap = min(gap, width / 4)
        let usable = max(0, width - gap)
        let leftW = (usable * r).rounded()
        let left = Rect(x: x, y: y, width: leftW, height: height)
        let right = Rect(x: x + leftW + gap, y: y, width: usable - leftW, height: height)
        return (left, right)
    }

    /// Splits vertically (stacked). `ratio` is the share of the top part.
    public func splitRows(ratio: Double, gap: Double) -> (Rect, Rect) {
        let r = ratio.clamped(to: 0.05...0.95), gap = min(gap, height / 4)
        let usable = max(0, height - gap)
        let topH = (usable * r).rounded()
        let top = Rect(x: x, y: y, width: width, height: topH)
        let bottom = Rect(x: x, y: y + topH + gap, width: width, height: usable - topH)
        return (top, bottom)
    }

    /// Divides into `count` equal columns separated by `gap`.
    public func columns(_ count: Int, gap: Double) -> [Rect] {
        guard count > 0 else { return [] }
        let gap = min(gap, width / Double(2 * count)) // huge gaps never eat the windows
        let usable = max(0, width - gap * Double(count - 1))
        var result: [Rect] = []
        var cursor = x
        for i in 0..<count {
            let end = x + (usable * Double(i + 1) / Double(count)).rounded() + gap * Double(i)
            result.append(Rect(x: cursor, y: y, width: end - cursor, height: height))
            cursor = end + gap
        }
        return result
    }

    /// Divides into `count` equal rows separated by `gap`.
    public func rows(_ count: Int, gap: Double) -> [Rect] {
        guard count > 0 else { return [] }
        let gap = min(gap, height / Double(2 * count))
        let usable = max(0, height - gap * Double(count - 1))
        var result: [Rect] = []
        var cursor = y
        for i in 0..<count {
            let end = y + (usable * Double(i + 1) / Double(count)).rounded() + gap * Double(i)
            result.append(Rect(x: x, y: cursor, width: width, height: end - cursor))
            cursor = end + gap
        }
        return result
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

public enum Direction: String, CaseIterable {
    case left, right, up, down

    var phrase: String {
        switch self {
        case .left: return "on the left"
        case .right: return "on the right"
        case .up: return "above"
        case .down: return "below"
        }
    }
}

public enum Geometry {
    /// `frame`, moved onto the nearest of `areas` if its title bar can't be reached where it is:
    /// on a monitor that has been unplugged, or parked in a corner.
    public static func reachable(_ frame: Rect, on areas: [Rect]) -> Rect {
        let titleBar = Rect(x: frame.x, y: frame.y, width: frame.width, height: min(28, frame.height))
        if areas.isEmpty || areas.contains(where: { a in
            let seen = a.intersection(titleBar)
            return seen.width >= min(100, frame.width) && seen.height >= titleBar.height / 2
        }) { return frame }
        let distance: (Rect) -> Double = { a in
            let dx = a.midX - frame.midX, dy = a.midY - frame.midY
            return dx * dx + dy * dy
        }
        let area = areas.min { distance($0) < distance($1) }!
        let w = min(frame.width, area.width), h = min(frame.height, area.height)
        return Rect(x: frame.x.clamped(to: area.x...(area.maxX - w)), y: frame.y.clamped(to: area.y...(area.maxY - h)), width: w, height: h)
    }

    /// Where to park a window that's on another desktop: a bottom corner of its display, one point
    /// in sight (macOS pulls back windows that are fully off screen). Of the two corners, the one
    /// where it shows least on the `others`, so it never peeks out on the monitor next door.
    /// `full` is the whole screen: with monitors on both sides, going below the Dock hides more.
    public static func parkingFrame(width: Double, height: Double, area: Rect, full: Rect? = nil, others: [Rect]) -> Rect {
        let corners = [area, full ?? area].flatMap { screen in
            [Rect(x: area.maxX - 1, y: screen.maxY - 1, width: width, height: height),
             Rect(x: area.minX - width + 1, y: screen.maxY - 1, width: width, height: height)]
        }
        let shown: (Rect) -> Double = { frame in others.reduce(0) { $0 + $1.intersection(frame).area } }
        // The first of equals, so a lone display always uses its bottom right corner.
        return corners.dropFirst().reduce(corners[0]) { shown($1) < shown($0) ? $1 : $0 }
    }

    /// Finds the index of the rect that sits nearest to `rects[index]` in `direction`.
    /// Candidates must lie strictly on that side. Rects that overlap on the
    /// perpendicular axis are preferred, then the closest by edge distance.
    public static func neighbor(of index: Int, in rects: [Rect], direction: Direction) -> Int? {
        guard rects.indices.contains(index) else { return nil }
        let source = rects[index]
        var best: (index: Int, score: Double)?

        for (i, candidate) in rects.enumerated() where i != index {
            let primaryGap: Double
            let overlap: Double
            switch direction {
            case .left:
                guard candidate.midX < source.midX, candidate.maxX <= source.minX + 1 || candidate.midX < source.minX else { continue }
                primaryGap = max(0, source.minX - candidate.maxX)
                overlap = min(source.maxY, candidate.maxY) - max(source.minY, candidate.minY)
            case .right:
                guard candidate.midX > source.midX, candidate.minX >= source.maxX - 1 || candidate.midX > source.maxX else { continue }
                primaryGap = max(0, candidate.minX - source.maxX)
                overlap = min(source.maxY, candidate.maxY) - max(source.minY, candidate.minY)
            case .up:
                guard candidate.midY < source.midY, candidate.maxY <= source.minY + 1 || candidate.midY < source.minY else { continue }
                primaryGap = max(0, source.minY - candidate.maxY)
                overlap = min(source.maxX, candidate.maxX) - max(source.minX, candidate.minX)
            case .down:
                guard candidate.midY > source.midY, candidate.minY >= source.maxY - 1 || candidate.midY > source.maxY else { continue }
                primaryGap = max(0, candidate.minY - source.maxY)
                overlap = min(source.maxX, candidate.maxX) - max(source.minX, candidate.minX)
            }
            // Heavily penalise candidates that don't share an edge span with the source.
            let penalty = overlap > 0 ? 0 : 100_000 + abs(overlap)
            // Among overlapping candidates, prefer the one aligned closest to the source's top/left.
            let alignment: Double
            switch direction {
            case .left, .right: alignment = abs(candidate.minY - source.minY) * 0.01
            case .up, .down: alignment = abs(candidate.minX - source.minX) * 0.01
            }
            let score = primaryGap + penalty + alignment
            if best == nil || score < best!.score {
                best = (i, score)
            }
        }
        return best?.index
    }
}
