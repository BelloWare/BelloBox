import CoreGraphics
import Foundation

/// An area being dragged out, in flipped local points. ⇧ makes it square, ⌥ grows it from
/// the middle, and Space moves it as a whole, as in the system's own capture.
struct CaptureDrag: Equatable {
    private(set) var start: CGPoint
    private(set) var current: CGPoint
    var isMoving = false
    var isSquare = false
    var isCentered = false
    let bounds: CGRect

    init(at point: CGPoint, bounds: CGRect) {
        start = RegionCaptureGeometry.clampedPoint(point, to: bounds)
        current = start
        self.bounds = bounds
    }

    mutating func drag(to point: CGPoint) {
        let point = RegionCaptureGeometry.clampedPoint(point, to: bounds)
        guard isMoving else { current = point; return }
        // The whole area stays on the display.
        let rect = rect
        let dx = min(max(point.x - current.x, bounds.minX - rect.minX), bounds.maxX - rect.maxX)
        let dy = min(max(point.y - current.y, bounds.minY - rect.minY), bounds.maxY - rect.maxY)
        start.x += dx
        start.y += dy
        current.x += dx
        current.y += dy
    }

    var rect: CGRect {
        var width = abs(current.x - start.x), height = abs(current.y - start.y)
        let left = current.x < start.x, up = current.y < start.y
        // Room on the side the pointer is on, or on the tighter side when growing both ways.
        var roomX = left ? start.x - bounds.minX : bounds.maxX - start.x
        var roomY = up ? start.y - bounds.minY : bounds.maxY - start.y
        if isCentered {
            roomX = min(start.x - bounds.minX, bounds.maxX - start.x)
            roomY = min(start.y - bounds.minY, bounds.maxY - start.y)
        }
        if isSquare {
            width = min(max(width, height), roomX, roomY)
            height = width
        } else {
            width = min(width, roomX)
            height = min(height, roomY)
        }
        if isCentered { return CGRect(x: start.x - width, y: start.y - height, width: 2 * width, height: 2 * height) }
        return CGRect(x: left ? start.x - width : start.x, y: up ? start.y - height : start.y, width: width, height: height)
    }
}

/// A corner dragged close to the edge of a window lands exactly on it.
enum CaptureSnapping {
    static let distance: CGFloat = 5

    /// `windows` are frames in front-to-back order. Only an edge that can be seen at the
    /// pointer counts; one hidden under another window would pull without a visible reason.
    static func snapped(_ point: CGPoint, windows: [CGRect], bounds: CGRect) -> CGPoint {
        func visible(_ index: Int, at inside: CGPoint) -> Bool { windows.firstIndex { $0.contains(inside) } == index }
        var best = (x: point.x, y: point.y, dx: distance, dy: distance)
        for (index, frame) in windows.enumerated() {
            if point.y >= frame.minY - distance, point.y <= frame.maxY + distance {
                let y = min(max(point.y, frame.minY + 1), frame.maxY - 1)
                for (edge, inside) in [(frame.minX, frame.minX + 1), (frame.maxX, frame.maxX - 1)] where edge > bounds.minX && edge < bounds.maxX {
                    let away = abs(edge - point.x)
                    if away < best.dx, visible(index, at: CGPoint(x: inside, y: y)) { best.x = edge; best.dx = away }
                }
            }
            if point.x >= frame.minX - distance, point.x <= frame.maxX + distance {
                let x = min(max(point.x, frame.minX + 1), frame.maxX - 1)
                for (edge, inside) in [(frame.minY, frame.minY + 1), (frame.maxY, frame.maxY - 1)] where edge > bounds.minY && edge < bounds.maxY {
                    let away = abs(edge - point.y)
                    if away < best.dy, visible(index, at: CGPoint(x: x, y: inside)) { best.y = edge; best.dy = away }
                }
            }
        }
        return CGPoint(x: best.x, y: best.y)
    }
}

/// The last area that was picked, so it can be picked again with Return.
struct LastCaptureArea: Codable, Equatable {
    /// Flipped local points on the display.
    var x, y, width, height: CGFloat
    var displayID: UInt32

    static let key = "lastCaptureArea"

    init(rect: CGRect, displayID: UInt32) {
        (x, y, width, height) = (rect.minX, rect.minY, rect.width, rect.height)
        self.displayID = displayID
    }

    static func load(from defaults: UserDefaults) -> LastCaptureArea? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// The part that is on a display of this size, or nil when too little is left of it.
    func rect(in bounds: CGRect) -> CGRect? {
        guard [x, y, width, height].allSatisfy(\.isFinite) else { return nil }
        let rect = CGRect(x: x, y: y, width: width, height: height).intersection(bounds)
        guard !rect.isNull, rect.width >= RegionCaptureGeometry.minimumAreaSize, rect.height >= RegionCaptureGeometry.minimumAreaSize else { return nil }
        return rect
    }
}
