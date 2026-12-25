import AppKit
import CoreGraphics

enum StitchError: LocalizedError, Equatable {
    case noFrames
    case captureAreaChanged
    case cannotRender
    case outputTooTall(Int)

    var errorDescription: String? {
        switch self {
        case .noFrames:
            return "No frames were captured for scrolling screenshot."
        case .captureAreaChanged:
            return "The capture area changed size."
        case .cannotRender:
            return "Could not stitch the captured frames."
        case let .outputTooTall(height):
            return "The stitched screenshot would be too tall (\(height) px)."
        }
    }
}

enum ImageStitcher {
    /// With `droppingToFit`, frames at the end that would exceed the height limit are left
    /// out; otherwise too many of them is an error.
    static func stitch(_ frames: [CGImage], config: StitchConfig = .default, droppingToFit: Bool = false) throws -> StitchResult {
        if Task.isCancelled { throw CancellationError() }
        let orderedFrames = orderedFramesForStitching(frames, direction: config.direction)
        guard let firstEntry = orderedFrames.first else { throw StitchError.noFrames }
        let first = firstEntry.image
        var normalized: [(frameIndex: Int, image: CGImage)] = []
        normalized.reserveCapacity(frames.count)
        for entry in orderedFrames {
            if Task.isCancelled { throw CancellationError() }
            let image = entry.image.width == first.width ? entry.image : try resize(entry.image, width: first.width)
            normalized.append((frameIndex: entry.frameIndex, image: image))
        }

        var placements = [FramePlacement(frameIndex: firstEntry.frameIndex, y: 0, overlapWithPrevious: 0, confidence: 1, croppedTop: 0, croppedBottom: 0)]
        var y = first.height
        var warnings: [(order: Int, text: String)] = []

        // Sticky bars repeat on every frame: a header (browser chrome, toolbars) at the
        // top and/or a footer (status bar, input bar) at the bottom. Each frame's bars
        // are measured on that frame (a bar must repeat in the first and the previous
        // frame); both are skipped when matching, the header is cropped from every later
        // frame and the footer from every frame but the last, so the content hidden under
        // it is recovered from the next frame.
        let images = normalized.map(\.image)
        let grays = GrayCache()
        let headers = images.indices.map { index -> Int in
            guard config.removeRepeatedHeaderFooter, index > 0 else { return 0 }
            return stickyBandHeight(first: images[0], previous: images[index - 1], current: images[index], detect: { repeatedHeaderHeight(first: $0, current: $1, grays: grays) })
        }
        var footers = images.indices.map { index -> Int in
            guard config.removeRepeatedHeaderFooter, index > 0 else { return 0 }
            return stickyBandHeight(first: images[0], previous: images[index - 1], current: images[index], detect: { repeatedFooterHeight(first: $0, current: $1, grays: grays) })
        }
        if footers.count > 1 {
            footers[0] = footers[1]
        }

        for index in 1..<normalized.count {
            if Task.isCancelled { throw CancellationError() }
            let previous = normalized[index - 1].image
            let currentEntry = normalized[index]
            let current = currentEntry.image
            let header = headers[index]
            let previousFooter = footers[index - 1]
            let match = bestOverlap(
                previous: previous,
                current: current,
                config: config,
                skippingTopRows: header,
                skippingBottomRows: previousFooter,
                grays: grays
            )
            let overlap = match?.overlap ?? 0
            let confidence = match.map { 1 - $0.score } ?? 0
            if match == nil {
                warnings.append((index, "Frame \(currentEntry.frameIndex + 1) could not be matched to the frame before it, so the picture may be missing or repeating content at that seam."))
            } else if appearsUnchanged(previous: previous, current: current, grays: grays) {
                warnings.append((index, "Frame \(currentEntry.frameIndex + 1) looks almost the same as the frame before it, so it adds little or nothing."))
            } else if overlap > Int(CGFloat(current.height - header - footers[index]) * 0.88) {
                warnings.append((index, "Frame \(currentEntry.frameIndex + 1) looks almost the same as the frame before it, so it adds little or nothing."))
            }

            // The seam rows are drawn from the current frame rather than the previous one:
            // a bar at the bottom of the previous frame that was measured a little short,
            // or was too thin to detect at all, then never shows, and the document rows it
            // covered come from the frame that shows them.
            let slack = match == nil ? 0 : min(seamSlackRows, overlap)
            if match != nil, previousFooter + slack > 0 {
                placements[placements.count - 1].croppedBottom = previousFooter + slack
                y -= previousFooter + slack
            }
            let croppedTop = header + overlap - slack
            placements.append(FramePlacement(
                frameIndex: currentEntry.frameIndex,
                y: y - croppedTop,
                overlapWithPrevious: overlap,
                confidence: confidence,
                croppedTop: croppedTop,
                croppedBottom: 0
            ))
            y += current.height - croppedTop
            // A later frame can still take back this one's repeated footer, never more.
            if droppingToFit, y - (current.height + 2) / 3 > config.maxOutputHeightPx { break }
        }

        if droppingToFit {
            while y > config.maxOutputHeightPx, placements.count > 1 {
                placements.removeLast()
                let last = placements.count - 1
                placements[last].croppedBottom = 0
                y = placements[last].y + normalized[last].image.height
            }
        }
        let leftOut = normalized.count - placements.count
        guard y <= config.maxOutputHeightPx else { throw StitchError.outputTooTall(y) }
        guard let context = CGContext(
            data: nil,
            width: first.width,
            height: y,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: rgbSpace(of: first),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw StitchError.cannotRender
        }

        for (placementOrder, placement) in placements.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            let image = normalized[placementOrder].image
            let cropTop = placement.croppedTop
            let cropBottom = placement.croppedBottom
            let cropHeight = image.height - cropTop - cropBottom
            guard cropHeight > 0,
                  let cropped = image.cropping(to: CGRect(x: 0, y: cropTop, width: image.width, height: cropHeight))
            else { continue }
            let drawY = y - placement.y - cropTop - cropHeight
            context.draw(cropped, in: CGRect(x: 0, y: drawY, width: image.width, height: cropHeight))
        }

        guard let image = context.makeImage() else { throw StitchError.cannotRender }
        return StitchResult(image: image, placements: placements,
                            warnings: warnings.filter { $0.order < placements.count }.map(\.text), leftOut: leftOut)
    }

    /// The picture's own color space, so a Display P3 screen keeps its colors (and
    /// comparing two frames needs no conversion).
    fileprivate static func rgbSpace(of image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb, space.supportsOutput { return space }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Small gray copies of the frames, each made once while they are joined.
    final class GrayCache {
        private struct Key: Hashable { let image: ObjectIdentifier; let width: Int }
        // Keeps the image too: an address must not be reused while it is a key.
        private var copies: [Key: (CGImage, GrayImage)] = [:]
        fileprivate func gray(_ image: CGImage, width: Int) -> GrayImage? {
            let key = Key(image: ObjectIdentifier(image), width: width)
            if let copy = copies[key] { return copy.1 }
            guard let gray = GrayImage(image: image, targetWidth: width) else { return nil }
            copies[key] = (image, gray)
            return gray
        }
    }

    private static func orderedFramesForStitching(
        _ frames: [CGImage],
        direction: ScrollDirection
    ) -> [(frameIndex: Int, image: CGImage)] {
        let indexed = frames.enumerated().map { (frameIndex: $0.offset, image: $0.element) }
        switch direction {
        case .down:
            return indexed
        case .up:
            return Array(indexed.reversed())
        }
    }

    static func appearsUnchanged(previous: CGImage, current: CGImage, downsampleWidth: Int = 420, threshold: Double = 0.015, grays: GrayCache = GrayCache()) -> Bool {
        guard previous.width == current.width, previous.height == current.height,
              let previousGray = grays.gray(previous, width: downsampleWidth),
              let currentGray = grays.gray(current, width: downsampleWidth)
        else { return false }
        return previousGray.meanAbsoluteDifference(fullImageOf: currentGray, sideInset: 8) <= threshold
    }

    /// Finds how many rows of `current` (below its first `header` rows) repeat the bottom
    /// of `previous`. The coarse pass scans a downsampled copy in 4 px steps; the best
    /// candidate is then refined at full resolution before the confidence threshold is
    /// applied, so detailed content (text) is not rejected for a 1-2 px misalignment.
    /// Ties prefer the larger overlap, so blank seams never duplicate content.
    static func bestOverlap(
        previous: CGImage,
        current: CGImage,
        config: StitchConfig,
        skippingTopRows header: Int = 0,
        skippingBottomRows footer: Int = 0,
        grays: GrayCache = GrayCache()
    ) -> OverlapMatch? {
        guard let previousGray = grays.gray(previous, width: config.downsampleWidth),
              let currentGray = grays.gray(current, width: config.downsampleWidth)
        else { return nil }

        let header = max(0, min(header, current.height - 1))
        let footer = max(0, min(footer, previous.height - 1))
        let usableHeight = min(previous.height - footer, current.height - header)
        let maxOriginalOverlap = Int(CGFloat(usableHeight) * config.maxOverlapFraction)
        guard maxOriginalOverlap >= config.minOverlapPx else { return nil }
        let scale = CGFloat(previousGray.height) / CGFloat(previous.height)
        let scaledHeader = Int((CGFloat(header) * scale).rounded())
        let scaledFooter = Int((CGFloat(footer) * scale).rounded())
        let previousEnd = previousGray.height - scaledFooter

        var best: OverlapMatch?
        var scores: [Double] = []
        for overlap in stride(from: config.minOverlapPx, through: maxOriginalOverlap, by: 4) {
            if Task.isCancelled { return nil }
            let scaledOverlap = max(1, Int(CGFloat(overlap) * scale))
            guard scaledOverlap < previousEnd, scaledHeader + scaledOverlap <= currentGray.height else { continue }
            let score = previousGray.meanAbsoluteDifference(
                rowsEndingAt: previousEnd,
                count: scaledOverlap,
                of: currentGray,
                rowsStartingAt: scaledHeader,
                sideInset: 8
            )
            scores.append(score)
            let isBetter = best.map { candidate in
                score < candidate.score - 0.0001 || (abs(score - candidate.score) <= 0.0001 && overlap > candidate.overlap)
            } ?? true
            if isBetter {
                best = OverlapMatch(overlap: overlap, score: score)
            }
        }
        guard let best else { return nil }
        let refined = refineOverlap(previous: previous, current: current, around: best, header: header, footer: footer) ?? best
        guard refined.score <= config.scoreThreshold else { return nil }
        // A real overlap stands out from the other candidates; unrelated smooth content
        // can slip under the absolute threshold but scores like everything around it.
        if refined.score > 0.01, scores.count >= 5 {
            let median = scores.sorted()[scores.count / 2]
            guard refined.score <= median * 0.5 else { return nil }
        }
        return refined
    }

    /// Mean absolute difference (0...1) between two same-size frames, or nil when they
    /// cannot be compared.
    static func meanAbsoluteDifference(previous: CGImage, current: CGImage, downsampleWidth: Int = 420) -> Double? {
        guard previous.width == current.width, previous.height == current.height,
              let previousGray = GrayImage(image: previous, targetWidth: downsampleWidth),
              let currentGray = GrayImage(image: current, targetWidth: downsampleWidth)
        else { return nil }
        return previousGray.meanAbsoluteDifference(fullImageOf: currentGray, sideInset: 8)
    }

    /// The coarse search above steps 4 px at a downsampled resolution; this pass compares
    /// the candidate band at full resolution, one row at a time, so frames are placed at
    /// their exact offset and stitched output has no duplicated or missing rows. Ties keep
    /// the coarse candidate.
    private static func refineOverlap(previous: CGImage, current: CGImage, around coarse: OverlapMatch, header: Int, footer: Int) -> OverlapMatch? {
        let radius = 4
        let limit = min(previous.height - footer, current.height - header)
        let maxOverlap = min(coarse.overlap + radius, limit)
        let minOverlap = max(1, coarse.overlap - radius)
        guard maxOverlap >= minOverlap, maxOverlap > 0,
              let previousBand = previous.cropping(to: CGRect(x: 0, y: previous.height - footer - maxOverlap, width: previous.width, height: maxOverlap)),
              let currentBand = current.cropping(to: CGRect(x: 0, y: header, width: current.width, height: maxOverlap)),
              let previousGray = GrayImage(image: previousBand, targetWidth: previous.width),
              let currentGray = GrayImage(image: currentBand, targetWidth: current.width)
        else { return nil }
        func score(_ overlap: Int) -> Double {
            previousGray.meanAbsoluteDifference(bottomRows: overlap, of: currentGray, topRows: overlap, sideInset: 8)
        }
        var best = OverlapMatch(overlap: min(max(coarse.overlap, minOverlap), maxOverlap), score: score(min(max(coarse.overlap, minOverlap), maxOverlap)))
        for overlap in minOverlap...maxOverlap where overlap != best.overlap {
            if Task.isCancelled { return nil }
            let candidate = score(overlap)
            if candidate < best.score - 0.0005 {
                best = OverlapMatch(overlap: overlap, score: candidate)
            }
        }
        return best
    }

    /// A sticky band must be present in every frame: the smaller of the band shared with
    /// the first frame and the band shared with the previous frame, or 0.
    static func stickyBandHeight(
        first: CGImage,
        previous: CGImage,
        current: CGImage,
        detect: (CGImage, CGImage) -> Int?
    ) -> Int {
        guard let withFirst = detect(first, current), withFirst > 0 else { return 0 }
        guard let withPrevious = detect(previous, current), withPrevious > 0 else { return 0 }
        return min(withFirst, withPrevious)
    }

    /// Rows at a seam that are drawn from the later frame instead of the earlier one.
    static let seamSlackRows = 32

    /// Height of a band at the bottom of `current` that is identical to the bottom of
    /// `first` (a sticky footer such as a status or input bar), or nil when there is none.
    static func repeatedFooterHeight(first: CGImage, current: CGImage, grays: GrayCache = GrayCache()) -> Int? {
        repeatedBandHeight(first: first, current: current, grays: grays, atTop: false)
    }

    /// Height of a band at the top of `current` that is identical to the top of `first`
    /// (a sticky header), or nil when there is none.
    static func repeatedHeaderHeight(first: CGImage, current: CGImage, grays: GrayCache = GrayCache()) -> Int? {
        repeatedBandHeight(first: first, current: current, grays: grays, atTop: true)
    }

    /// Finds a band at the top or bottom of `current` that repeats the same band of
    /// `first`. An 8 px scan on a downsampled copy finds the rough size; the edge is then
    /// walked row by row at full resolution so bars of any height come out exact.
    private static func repeatedBandHeight(first: CGImage, current: CGImage, grays: GrayCache, atTop: Bool) -> Int? {
        guard first.width == current.width, first.height > 0, current.height > 0,
              let a = grays.gray(first, width: min(first.width, 420)),
              let b = grays.gray(current, width: min(current.width, 420))
        else { return nil }
        let cap = min(min(first.height, current.height) / 3, 240)
        guard cap >= 24 else { return nil }
        let scale = CGFloat(a.height) / CGFloat(first.height)

        func coarseScore(_ rows: Int) -> Double {
            let scaled = max(1, Int((CGFloat(rows) * scale).rounded()))
            guard scaled <= a.height, scaled <= b.height else { return 1 }
            return atTop
                ? a.meanAbsoluteDifference(topRows: scaled, of: b, topRows: scaled, sideInset: 12)
                : a.meanAbsoluteDifference(rowsEndingAt: a.height, count: scaled, of: b, rowsStartingAt: b.height - scaled, sideInset: 12)
        }
        var coarse = 0
        for rows in stride(from: 24, through: cap, by: 8) where coarseScore(rows) < 0.012 {
            coarse = rows
        }
        guard coarse > 0 else { return nil }

        // Refine the edge one row at a time at full resolution.
        let bandLimit = min(coarse + 8, cap)
        let firstBand = atTop
            ? CGRect(x: 0, y: 0, width: first.width, height: bandLimit)
            : CGRect(x: 0, y: first.height - bandLimit, width: first.width, height: bandLimit)
        let currentBand = atTop
            ? CGRect(x: 0, y: 0, width: current.width, height: bandLimit)
            : CGRect(x: 0, y: current.height - bandLimit, width: current.width, height: bandLimit)
        guard let fa = first.cropping(to: firstBand).flatMap({ GrayImage(image: $0, targetWidth: first.width) }),
              let fb = current.cropping(to: currentBand).flatMap({ GrayImage(image: $0, targetWidth: current.width) })
        else { return coarse }
        // Row `depth` counted from the band's outer edge (top edge for headers, bottom edge for footers).
        func rowsMatch(depth: Int) -> Bool {
            let ya = atTop ? depth : fa.height - 1 - depth
            let yb = atTop ? depth : fb.height - 1 - depth
            return fa.rowDifference(ya, other: fb, otherY: yb, sideInset: 12) < 0.02
        }
        var rows = min(coarse, bandLimit)
        while rows > 0, !rowsMatch(depth: rows - 1) { rows -= 1 }
        while rows < bandLimit, rowsMatch(depth: rows) { rows += 1 }
        guard rows >= 8 else { return nil }
        return rows
    }

    private static func resize(_ image: CGImage, width: Int) throws -> CGImage {
        let scale = CGFloat(width) / CGFloat(image.width)
        let height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: rgbSpace(of: image),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw StitchError.cannotRender
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let output = context.makeImage() else { throw StitchError.cannotRender }
        return output
    }
}

struct OverlapMatch: Equatable {
    var overlap: Int
    var score: Double
}

private struct GrayImage {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    init?(image: CGImage, targetWidth: Int) {
        let width = max(1, min(targetWidth, image.width))
        let scale = CGFloat(width) / CGFloat(image.width)
        let height = max(1, Int(CGFloat(image.height) * scale))
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: ImageStitcher.rgbSpace(of: image),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height)
        data.withUnsafeBufferPointer { data in
            pixels.withUnsafeMutableBufferPointer { pixels in
                for index in pixels.indices {
                    let red = UInt32(data[index * 4]), green = UInt32(data[index * 4 + 1]), blue = UInt32(data[index * 4 + 2])
                    // 0.299, 0.587 and 0.114 in 1/65536; they add up to exactly one.
                    pixels[index] = UInt8(truncatingIfNeeded: (red * 19_595 + green * 38_470 + blue * 7_471) >> 16)
                }
            }
        }
    }

    func meanAbsoluteDifference(bottomRows rows: Int, of other: GrayImage, topRows: Int, sideInset: Int) -> Double {
        meanAbsoluteDifference(
            firstY: height - rows,
            second: other,
            secondY: 0,
            rows: min(rows, topRows),
            sideInset: sideInset
        )
    }

    /// Compares this image's bottom `rows` with `rows` of `other` starting at `start`.
    func meanAbsoluteDifference(bottomRows rows: Int, of other: GrayImage, rowsStartingAt start: Int, sideInset: Int) -> Double {
        meanAbsoluteDifference(
            firstY: height - rows,
            second: other,
            secondY: start,
            rows: rows,
            sideInset: sideInset
        )
    }

    /// Compares this image's `count` rows ending at `end` with `count` rows of `other`
    /// starting at `start`.
    func meanAbsoluteDifference(rowsEndingAt end: Int, count: Int, of other: GrayImage, rowsStartingAt start: Int, sideInset: Int) -> Double {
        meanAbsoluteDifference(
            firstY: end - count,
            second: other,
            secondY: start,
            rows: count,
            sideInset: sideInset
        )
    }

    func meanAbsoluteDifference(topRows rows: Int, of other: GrayImage, topRows: Int, sideInset: Int) -> Double {
        meanAbsoluteDifference(
            firstY: 0,
            second: other,
            secondY: 0,
            rows: min(rows, topRows),
            sideInset: sideInset
        )
    }

    /// Difference between one row of this image and one row of `other`.
    func rowDifference(_ y: Int, other: GrayImage, otherY: Int, sideInset: Int) -> Double {
        meanAbsoluteDifference(firstY: y, second: other, secondY: otherY, rows: 1, sideInset: sideInset)
    }

    /// Mean absolute deviation from the mean over a band of rows (0 = uniform).
    func contrast(rowsFrom start: Int, count: Int, sideInset: Int) -> Double {
        let inset = min(sideInset, width / 4)
        let startX = inset
        let endX = max(startX + 1, width - inset)
        let rows = max(0, start)..<min(height, start + count)
        var total = 0.0
        var samples = 0
        for y in rows {
            for x in startX..<endX {
                total += Double(pixels[y * width + x])
                samples += 1
            }
        }
        guard samples > 0 else { return 0 }
        let mean = total / Double(samples)
        var deviation = 0.0
        for y in rows {
            for x in startX..<endX {
                deviation += abs(Double(pixels[y * width + x]) - mean)
            }
        }
        return deviation / Double(samples) / 255.0
    }

    func meanAbsoluteDifference(fullImageOf other: GrayImage, sideInset: Int) -> Double {
        meanAbsoluteDifference(
            firstY: 0,
            second: other,
            secondY: 0,
            rows: min(height, other.height),
            sideInset: sideInset
        )
    }

    private func meanAbsoluteDifference(firstY: Int, second: GrayImage, secondY: Int, rows: Int, sideInset: Int) -> Double {
        let compareWidth = min(width, second.width)
        let inset = min(sideInset, compareWidth / 4)
        let startX = inset
        let endX = max(startX + 1, compareWidth - inset)
        var total = 0
        var count = 0
        pixels.withUnsafeBufferPointer { a in
            second.pixels.withUnsafeBufferPointer { b in
                for row in 0..<rows {
                    let y1 = firstY + row
                    let y2 = secondY + row
                    guard y1 >= 0, y1 < height, y2 >= 0, y2 < second.height else { continue }
                    var line: Int32 = 0
                    for x in startX..<endX {
                        line &+= abs(Int32(a[y1 * width + x]) - Int32(b[y2 * second.width + x]))
                    }
                    total += Int(line)
                    count += endX - startX
                }
            }
        }
        guard count > 0 else { return 1 }
        return Double(total) / Double(count) / 255.0
    }
}
