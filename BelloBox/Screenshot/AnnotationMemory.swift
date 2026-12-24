import CoreGraphics
import Foundation

/// The colours, sizes and shapes used last, kept for the next screenshot. Sizes are in
/// points, so a line drawn on a Retina display looks the same on any other.
struct AnnotationMemory: Codable, Equatable {
    var color = AnnotationStyle.default.strokeColor
    var lineWidth: CGFloat = 4
    var fontSize: CGFloat = 18
    var shape = AnnotationShape.box
    var arrowEnds = ArrowEnds.end
    var labelPlate = false
    var highlight = AnnotationStyle.highlightColor
    var maskFill = AnnotationStyle.redactionFillColor
    var maskPattern = MaskPattern.stripes
    var eraserWidth: CGFloat = 12

    static let lineWidths: ClosedRange<CGFloat> = 1...12
    static let fontSizes: ClosedRange<CGFloat> = 10...72
    static let key = "screenshotAnnotationStyle"

    static func load(from defaults: UserDefaults) -> AnnotationMemory {
        guard let data = defaults.data(forKey: key), var memory = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        memory.lineWidth = clamp(memory.lineWidth, lineWidths, 4)
        memory.fontSize = clamp(memory.fontSize, fontSizes, 18)
        memory.eraserWidth = clamp(memory.eraserWidth, 3...96, 12)
        return memory
    }

    init() {}

    /// A value that is missing or unknown falls back by itself; the others are kept.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ fallback: Value) -> Value { (try? values.decode(Value.self, forKey: key)) ?? fallback }
        color = read(.color, color)
        lineWidth = read(.lineWidth, lineWidth)
        fontSize = read(.fontSize, fontSize)
        shape = read(.shape, shape)
        arrowEnds = read(.arrowEnds, arrowEnds)
        labelPlate = read(.labelPlate, labelPlate)
        highlight = read(.highlight, highlight)
        maskFill = read(.maskFill, maskFill)
        maskPattern = read(.maskPattern, maskPattern)
        eraserWidth = read(.eraserWidth, eraserWidth)
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    private static func clamp(_ value: CGFloat, _ range: ClosedRange<CGFloat>, _ fallback: CGFloat) -> CGFloat {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }

    /// The style new drawings get on an image with `scale` pixels per point.
    func style(scale: CGFloat) -> AnnotationStyle {
        AnnotationStyle(strokeColor: color, fillColor: nil, lineWidth: (lineWidth * scale).rounded(), opacity: 1,
                        fontSize: (fontSize * scale).rounded(), maskPattern: .stripes,
                        shape: shape, arrowEnds: arrowEnds, labelPlate: labelPlate)
    }
}
