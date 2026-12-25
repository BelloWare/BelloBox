import CoreGraphics

/// A grab point of the picked drawing.
enum AnnotationHandle: Hashable {
    case start
    case end
    case edge(SelectionHandle)
}

/// Resizing a drawing after it is on the screenshot. All values are document pixels.
enum AnnotationResize {
    /// Arrows have two ends, boxes eight points; pen strokes, labels and steps have none
    /// (their size is a style).
    static func handles(for annotation: ScreenshotAnnotation) -> [(handle: AnnotationHandle, point: CGPoint)] {
        switch annotation.kind {
        case let .arrow(start, end):
            return [(.start, start), (.end, end)]
        case let .rectangle(rect), let .highlight(rect), let .blur(rect):
            return SelectionHandle.allCases.map { (.edge($0), SelectionResizeGeometry.handlePosition($0, in: rect.standardized)) }
        case .freehand, .text, .step:
            return []
        }
    }

    /// The drawing with `handle` dragged to `point`. Dragging an edge past the opposite one
    /// turns the box over instead of stopping. Erased parts keep their place in the drawing.
    static func resized(_ annotation: ScreenshotAnnotation, handle: AnnotationHandle, to point: CGPoint, constrained: Bool, minimum: CGFloat = 3) -> ScreenshotAnnotation {
        var result = annotation
        switch (annotation.kind, handle) {
        case let (.arrow(start, end), .start):
            let moved = constrained ? snapped(point, from: end) : point
            guard hypot(moved.x - end.x, moved.y - end.y) >= minimum else { return annotation }
            result.kind = .arrow(start: moved, end: end)
            result.erasures = turned(annotation.erasures, from: (start, end), to: (moved, end))
        case let (.arrow(start, end), .end):
            let moved = constrained ? snapped(point, from: start) : point
            guard hypot(moved.x - start.x, moved.y - start.y) >= minimum else { return annotation }
            result.kind = .arrow(start: start, end: moved)
            result.erasures = turned(annotation.erasures, from: (start, end), to: (start, moved))
        case let (.rectangle(rect), .edge(edge)), let (.highlight(rect), .edge(edge)), let (.blur(rect), .edge(edge)):
            let old = rect.standardized
            let new = box(old, edge: edge, to: point, square: constrained && edge.isCorner, minimum: minimum)
            switch annotation.kind {
            case .rectangle: result.kind = .rectangle(new)
            case .highlight: result.kind = .highlight(new)
            default: result.kind = .blur(new)
            }
            result.erasures = annotation.erasures.map { stroke in
                EraserStroke(points: stroke.points.map {
                    CGPoint(x: new.minX + ($0.x - old.minX) * new.width / max(old.width, 1),
                            y: new.minY + ($0.y - old.minY) * new.height / max(old.height, 1))
                }, width: stroke.width)
            }
        default:
            break
        }
        return result
    }

    private static func box(_ rect: CGRect, edge: SelectionHandle, to point: CGPoint, square: Bool, minimum: CGFloat) -> CGRect {
        let anchor = CGPoint(x: edge.movesLeftEdge ? rect.maxX : rect.minX, y: edge.movesTopEdge ? rect.maxY : rect.minY)
        var corner = CGPoint(x: edge.movesLeftEdge || edge.movesRightEdge ? point.x : rect.maxX,
                             y: edge.movesTopEdge || edge.movesBottomEdge ? point.y : rect.maxY)
        if square { corner = squared(corner, from: anchor) }
        if abs(corner.x - anchor.x) < minimum { corner.x = anchor.x + (corner.x < anchor.x ? -minimum : minimum) }
        if abs(corner.y - anchor.y) < minimum { corner.y = anchor.y + (corner.y < anchor.y ? -minimum : minimum) }
        return CGRect(x: min(anchor.x, corner.x), y: min(anchor.y, corner.y), width: abs(corner.x - anchor.x), height: abs(corner.y - anchor.y))
    }

    /// The nearest point that makes the line from `origin` level, upright or diagonal (⇧).
    static func snapped(_ point: CGPoint, from origin: CGPoint) -> CGPoint {
        let dx = point.x - origin.x, dy = point.y - origin.y
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        let length = max(0, dx * cos(angle) + dy * sin(angle))
        return CGPoint(x: origin.x + length * cos(angle), y: origin.y + length * sin(angle))
    }

    /// The corner that makes the box from `origin` a square (⇧).
    static func squared(_ point: CGPoint, from origin: CGPoint) -> CGPoint {
        let dx = point.x - origin.x, dy = point.y - origin.y
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: origin.x + (dx < 0 ? -side : side), y: origin.y + (dy < 0 ? -side : side))
    }

    /// Holes in an arrow turn and stretch with it.
    private static func turned(_ erasures: [EraserStroke], from old: (CGPoint, CGPoint), to new: (CGPoint, CGPoint)) -> [EraserStroke] {
        guard !erasures.isEmpty else { return [] }
        let a = CGPoint(x: old.1.x - old.0.x, y: old.1.y - old.0.y), b = CGPoint(x: new.1.x - new.0.x, y: new.1.y - new.0.y)
        let length = a.x * a.x + a.y * a.y
        guard length > 0 else { return erasures }
        // The complex quotient b / a: one rotation and one scale.
        let re = (b.x * a.x + b.y * a.y) / length, im = (b.y * a.x - b.x * a.y) / length
        return erasures.map { stroke in
            EraserStroke(points: stroke.points.map {
                let x = $0.x - old.0.x, y = $0.y - old.0.y
                return CGPoint(x: new.0.x + x * re - y * im, y: new.0.y + x * im + y * re)
            }, width: stroke.width)
        }
    }
}
