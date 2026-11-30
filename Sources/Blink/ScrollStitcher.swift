import CoreGraphics
import Foundation

/// A BGRA frame (premultiplied-first, little endian — what ScreenCaptureKit delivers) that is
/// only borrowed for the duration of one call.
struct BGRAFrame {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let base: UnsafeRawPointer

    func row(_ y: Int) -> UnsafeRawPointer { base + y * bytesPerRow }
}

/// Builds one tall image from frames of a fixed viewport while the user scrolls vertically.
///
/// Each frame is reduced to a compact per-row signature (mean luminance in column bins). The
/// vertical offset to the last accepted frame is found by matching the overlapping rows, and only
/// rows that have never been seen are kept, so memory grows with the page, not with the frame count.
///
/// - Sticky headers and footers: rows that stay identical while the content moves are detected on
///   the first scroll and excluded from matching. The output gets the header of the top-most frame
///   and the footer of the bottom-most frame, so they appear once.
/// - Reverse scrolling: the position is tracked in both directions; scrolling above the starting
///   point extends the image upwards.
/// - Uncertainty: if the best offset isn't clearly better than the alternatives (blank or repeating
///   content, a jump larger than the viewport, content that changed), the frame is rejected and the
///   last good frame stays the reference until a frame matches again.
final class ScrollStitcher {
    enum Outcome: Equatable {
        /// Nothing has scrolled yet.
        case waiting
        /// The frame shows the same position as before.
        case unchanged
        /// Content moved by `offset` rows (positive = scrolled down); `newRows` were added.
        case moved(offset: Int, newRows: Int)
        /// No offset could be determined with confidence; the frame was ignored.
        case uncertain
        /// The output reached its size limit; further content is ignored.
        case limitReached
    }

    struct Configuration {
        /// Hard cap on the output height in pixels.
        var maxOutputHeight = 30_000
        /// Hard cap on the bytes kept for the output (4 bytes per pixel).
        var maxOutputBytes = 320 * 1024 * 1024
    }

    let width: Int
    let height: Int
    let colorSpace: CGColorSpace
    let maxHeight: Int

    private(set) var isLocked = false
    /// Why the last frame was rejected (for the log).
    private(set) var lastRejection = ""
    /// The last accepted non-zero offset: scrolling is smooth, so the next one is usually close.
    private var lastMotion = 0
    private var rowCosts = [Float](repeating: 0, count: 256)
    private(set) var limitReached = false
    /// Height of the detected sticky header / footer, in pixels.
    private(set) var headerHeight = 0
    private(set) var footerHeight = 0

    private let rowBytes: Int
    private let bins: Int
    private let binRanges: [Range<Int>]

    private var reference: [Float] = [] {
        didSet { referenceDetail = Self.detailPrefix(reference, bins: bins) }
    }
    /// Prefix sums of "this reference row has visible detail", for counting detail in an overlap.
    private var referenceDetail: [Int] = []
    /// Full copy of the reference frame until the first scroll fixes header and footer.
    private var initialFrame = Data()

    /// Content coordinates: y = 0 is the top of the middle (non-sticky) region in the first frame.
    private var position = 0
    private var minY = 0
    private var maxY = 0
    /// Rows [0, maxY) in order.
    private var below = Data()
    /// Rows [minY, 0) in reverse order: the first stored row is y = -1.
    private var above = Data()
    private var header = Data()
    private var footer = Data()

    init(firstFrame frame: BGRAFrame, colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
         configuration: Configuration = Configuration()) {
        width = frame.width
        height = frame.height
        self.colorSpace = colorSpace
        rowBytes = frame.width * 4
        maxHeight = max(frame.height, min(configuration.maxOutputHeight, configuration.maxOutputBytes / max(rowBytes, 1)))

        // Ignore the outer columns: overlay scroll bars and window edges change while scrolling.
        let x0 = frame.width * 2 / 100
        let x1 = frame.width - max(frame.width * 5 / 100, min(frame.width / 4, 24))
        let usable = max(x1 - x0, 1)
        let binCount = max(4, min(64, usable / 12))
        let frameWidth = frame.width
        bins = binCount
        binRanges = (0..<binCount).map { b in
            let start = x0 + usable * b / binCount
            let end = max(start + 1, x0 + usable * (b + 1) / binCount)
            return start..<min(end, frameWidth)
        }
        reference = signature(of: frame)
        referenceDetail = Self.detailPrefix(reference, bins: bins)   // didSet doesn't run in init
        initialFrame = copyRows(of: frame, 0..<frame.height)
    }

    /// Total height of the stitched image so far, in pixels.
    var outputHeight: Int { isLocked ? headerHeight + (maxY - minY) + footerHeight : height }

    // MARK: Processing

    func process(_ frame: BGRAFrame) -> Outcome {
        guard frame.width == width, frame.height == height else { return .uncertain }
        let current = signature(of: frame)

        if !isLocked {
            // Sticky bands: leading and trailing rows that did not change. First with a strict
            // threshold, then again with one based on the noise level of the resulting match.
            var (top, bottom) = stickyBands(current, threshold: 0.25)
            if top == height { return .waiting }
            guard var match = bestOffset(current, top: top, middle: height - top - bottom) else { return .uncertain }
            if match.offset != 0 {
                let refined = stickyBands(current, threshold: max(0.25, match.cost * 1.6 + 0.3))
                if refined != (top, bottom), let again = bestOffset(current, top: refined.top, middle: height - refined.top - refined.bottom) {
                    (top, bottom) = refined
                    match = again
                }
            }
            if match.offset == 0 {
                // Something animated but nothing scrolled: start again from this frame.
                reference = current
                initialFrame = copyRows(of: frame, 0..<height)
                return .waiting
            }

            lock(top: top, bottom: bottom)
            return apply(offset: match.offset, frame: frame, signature: current)
        }

        guard let match = bestOffset(current, top: headerHeight, middle: height - headerHeight - footerHeight)?.offset else {
            return .uncertain
        }
        if match == 0 {
            reference = current
            return .unchanged
        }
        return apply(offset: match, frame: frame, signature: current)
    }

    /// Leading / trailing rows whose difference to the reference stays below `threshold`.
    /// A single row above it is tolerated when the two rows after it are below, so one noisy row
    /// doesn't end a band early (a band that is too short would leak sticky rows into the content).
    private func stickyBands(_ current: [Float], threshold: Float) -> (top: Int, bottom: Int) {
        func same(_ y: Int) -> Bool { rowCost(reference, y, current, y) < threshold }
        func scan(_ rows: [Int]) -> Int {
            var count = 0
            while count < rows.count {
                if same(rows[count]) { count += 1; continue }
                if count + 2 < rows.count, same(rows[count + 1]), same(rows[count + 2]) { count += 3; continue }
                break
            }
            return count
        }
        let top = scan(Array(0..<height))
        if top == height { return (height, 0) }
        let bottom = scan(Array((top..<height).reversed()))
        return (min(top, height * 35 / 100), min(bottom, height * 25 / 100))
    }

    private func lock(top: Int, bottom: Int) {
        headerHeight = top
        footerHeight = bottom
        let middle = height - top - bottom
        initialFrame.withUnsafeBytes { raw in
            let base = raw.baseAddress!
            header = Data(bytes: base, count: top * rowBytes)
            below = Data(bytes: base + top * rowBytes, count: middle * rowBytes)
            footer = Data(bytes: base + (top + middle) * rowBytes, count: bottom * rowBytes)
        }
        initialFrame = Data()
        position = 0
        minY = 0
        maxY = middle
        isLocked = true
    }

    private func apply(offset: Int, frame: BGRAFrame, signature: [Float]) -> Outcome {
        let middle = height - headerHeight - footerHeight
        position += offset
        lastMotion = offset
        reference = signature
        var added = 0
        var hitLimit = false

        if position + middle > maxY {
            let wanted = position + middle - maxY
            let room = max(0, maxHeight - outputHeight)
            let count = min(wanted, room)
            if count < wanted { hitLimit = true }
            if count > 0 && position <= maxY {
                // New rows are at the bottom of the middle region.
                let first = headerHeight + middle - wanted
                below.append(copyRows(of: frame, first..<(first + count)))
                maxY += count
                added += count
                if !hitLimit {
                    footer = copyRows(of: frame, (height - footerHeight)..<height)
                }
            }
        }
        if position < minY {
            let wanted = minY - position
            let room = max(0, maxHeight - outputHeight)
            let count = min(wanted, room)
            if count < wanted { hitLimit = true }
            if count > 0 && position + middle >= minY {
                // Rows above the previous top, stored nearest-first.
                for y in stride(from: minY - 1, through: minY - count, by: -1) {
                    let frameRow = headerHeight + (y - position)
                    above.append(Data(bytes: frame.row(frameRow), count: rowBytes))
                }
                minY -= count
                added += count
                if !hitLimit {
                    header = copyRows(of: frame, 0..<headerHeight)
                }
            }
        }

        if hitLimit {
            limitReached = true
            return .limitReached
        }
        return .moved(offset: offset, newRows: added)
    }

    // MARK: Matching

    /// Content offset of `current` relative to the reference (positive = content moved up,
    /// i.e. the user scrolled down), or nil when no offset is clearly right.
    private func bestOffset(_ current: [Float], top: Int, middle: Int) -> (offset: Int, cost: Float)? {
        guard middle >= 16 else { return nil }
        // Keep at least a fifth of the viewport overlapping between frames.
        let minOverlap = max(12, middle / 5)
        let maxShift = middle - minOverlap

        // Cheap check first: most frames while the user isn't scrolling are identical.
        if cost(offset: 0, current, top: top, middle: middle, samples: 160) < 0.05 { return (0, 0) }

        // Coarse pass over every offset.
        var coarse = [Float](repeating: .infinity, count: 2 * maxShift + 1)
        for d in -maxShift...maxShift {
            coarse[d + maxShift] = cost(offset: d, current, top: top, middle: middle, samples: 40)
        }

        // Up to 6 well-separated candidates, refined with many more rows.
        var order = Array(coarse.indices)
        order.sort { coarse[$0] < coarse[$1] }
        var candidates: [Int] = []
        for index in order {
            let d = index - maxShift
            if candidates.allSatisfy({ abs($0 - d) > 4 }) { candidates.append(d) }
            if candidates.count == 6 { break }
        }

        var refined: [(offset: Int, cost: Float)] = []
        for c in candidates {
            // Localise with every row (a one-pixel shift only changes glyph edges, which the
            // trimmed cost would ignore), then judge the match with the trimmed cost.
            var best = (offset: c, cost: Float.infinity)
            for d in max(-maxShift, c - 3)...min(maxShift, c + 3) {
                let value = cost(offset: d, current, top: top, middle: middle, samples: 200)
                if value < best.cost { best = (d, value) }
            }
            best.cost = cost(offset: best.offset, current, top: top, middle: middle, samples: 200, trimmed: true)
            refined.append(best)
        }
        refined.sort { $0.cost < $1.cost }
        guard let first = refined.first else { return nil }
        let second = refined.dropFirst().first { abs($0.offset - first.offset) > 4 }?.cost ?? .infinity

        func describe(_ reason: String, _ m: (offset: Int, cost: Float)) -> String {
            String(format: "%@: best %d (cost %.2f), next %.2f, last motion %d", reason, m.offset, m.cost, second, lastMotion)
        }

        // Accept a close match that is clearly better than any other offset, relative to the
        // noise level (the cost of the best match itself).
        var chosen: (offset: Int, cost: Float)?
        if first.cost <= 8, second >= first.cost * 2, second - first.cost >= 0.5 {
            chosen = first
        } else if lastMotion != 0 {
            // Repetitive layouts (lists, chats) have several similar offsets. While the user is
            // scrolling smoothly, prefer the candidate that continues the current motion — if it
            // is as good as the best and clearly better than everything else.
            let tolerance = max(8, abs(lastMotion) / 2 + 4)
            if let predicted = refined.first(where: { abs($0.offset - lastMotion) <= tolerance }),
               predicted.cost <= 8, predicted.cost <= first.cost * 1.15 + 0.1 {
                let others = refined.filter { abs($0.offset - predicted.offset) > 4 }.map(\.cost).min() ?? .infinity
                if others >= predicted.cost * 1.25 + 0.2 { chosen = predicted }
            }
        }
        guard let match = chosen else {
            lastRejection = describe(first.cost > 8 ? "no close match" : "ambiguous", first)
            return nil
        }
        // The overlap must actually contain detail. Blank rows match at any offset, so a
        // "unique" match made only of blank rows is a coincidence, not an alignment.
        let start = match.offset >= 0 ? top + match.offset : top
        let end = match.offset >= 0 ? top + middle : top + middle + match.offset
        guard referenceDetail[end] - referenceDetail[start] >= max(6, middle / 50) else {
            lastRejection = describe("overlap has no detail", match)
            return nil
        }
        return match
    }

    /// Mean (clipped) luminance difference between reference and current over the overlap that
    /// `offset` implies, using `samples` evenly spread rows.
    /// With `trimmed`, the worst 20 % of rows are ignored, so a local change that doesn't scroll
    /// (hover highlight, animation, video, blinking caret) can't spoil an otherwise exact match.
    private func cost(offset d: Int, _ current: [Float], top: Int, middle: Int, samples: Int, trimmed: Bool = false) -> Float {
        let overlap = middle - abs(d)
        guard overlap > 0 else { return .infinity }
        let n = min(overlap, samples, rowCosts.count)
        var total: Float = 0
        reference.withUnsafeBufferPointer { ref in
            current.withUnsafeBufferPointer { cur in
                for k in 0..<n {
                    let i = n == 1 ? 0 : k * (overlap - 1) / (n - 1)
                    let refRow = d >= 0 ? top + d + i : top + i
                    let curRow = d >= 0 ? top + i : top - d + i
                    var sum: Float = 0
                    let a = refRow * bins, b = curRow * bins
                    for j in 0..<bins { sum += min(abs(ref[a + j] - cur[b + j]), 48) }
                    if trimmed { rowCosts[k] = sum } else { total += sum }
                }
            }
        }
        guard trimmed else { return total / Float(n * bins) }
        let keep = max(1, n * 8 / 10)
        rowCosts.withUnsafeMutableBufferPointer { buffer in
            var rows = UnsafeMutableBufferPointer(rebasing: buffer[0..<n])
            rows.sort()
            for k in 0..<keep { total += rows[k] }
        }
        return total / Float(keep * bins)
    }

    /// prefix[i] = number of rows before i that are not flat (text, edges, images).
    private static func detailPrefix(_ sig: [Float], bins: Int) -> [Int] {
        let rows = bins > 0 ? sig.count / bins : 0
        var prefix = [Int](repeating: 0, count: rows + 1)
        for y in 0..<rows {
            var mean: Float = 0
            for j in 0..<bins { mean += sig[y * bins + j] }
            mean /= Float(bins)
            var spread: Float = 0
            var change: Float = 0
            for j in 0..<bins {
                spread += abs(sig[y * bins + j] - mean)
                if y > 0 { change += abs(sig[y * bins + j] - sig[(y - 1) * bins + j]) }
            }
            let detailed = spread / Float(bins) > 2.5 || change / Float(bins) > 2.5
            prefix[y + 1] = prefix[y] + (detailed ? 1 : 0)
        }
        return prefix
    }

    private func rowCost(_ a: [Float], _ ai: Int, _ b: [Float], _ bi: Int) -> Float {
        var sum: Float = 0
        for j in 0..<bins { sum += abs(a[ai * bins + j] - b[bi * bins + j]) }
        return sum / Float(bins)
    }

    private func signature(of frame: BGRAFrame) -> [Float] {
        var out = [Float](repeating: 0, count: frame.height * bins)
        out.withUnsafeMutableBufferPointer { sig in
            for y in 0..<frame.height {
                let p = frame.row(y).assumingMemoryBound(to: UInt8.self)
                for (b, range) in binRanges.enumerated() {
                    var sum = 0
                    var count = 0
                    var x = range.lowerBound
                    while x < range.upperBound {
                        let o = x * 4
                        sum += (Int(p[o + 2]) * 54 + Int(p[o + 1]) * 183 + Int(p[o]) * 19) >> 8
                        count += 1
                        x += 1
                    }
                    sig[y * bins + b] = Float(sum) / Float(max(count, 1))
                }
            }
        }
        return out
    }

    private func copyRows(of frame: BGRAFrame, _ rows: Range<Int>) -> Data {
        var data = Data(capacity: rows.count * rowBytes)
        for y in rows { data.append(Data(bytes: frame.row(y), count: rowBytes)) }
        return data
    }

    // MARK: Output

    /// Calls `body` with a function that returns the pointer to output row `y` (0 = top).
    private func withOutputRows<R>(_ body: (Int, (Int) -> UnsafeRawPointer) -> R) -> R {
        if !isLocked {
            return initialFrame.withUnsafeBytes { raw in
                body(height) { y in raw.baseAddress! + y * self.rowBytes }
            }
        }
        let rb = rowBytes, top = headerHeight, minY = minY, content = maxY - minY
        return header.withUnsafeBytes { h in
            above.withUnsafeBytes { a in
                below.withUnsafeBytes { b in
                    footer.withUnsafeBytes { f in
                        body(outputHeight) { y in
                            if y < top { return h.baseAddress! + y * rb }
                            let c = y - top
                            if c < content {
                                let contentY = c + minY
                                return contentY < 0 ? a.baseAddress! + (-contentY - 1) * rb : b.baseAddress! + contentY * rb
                            }
                            return f.baseAddress! + (c - content) * rb
                        }
                    }
                }
            }
        }
    }

    /// The full stitched image.
    func makeImage() -> CGImage? {
        withOutputRows { count, row in
            var data = Data(count: count * rowBytes)
            data.withUnsafeMutableBytes { out in
                for y in 0..<count {
                    (out.baseAddress! + y * rowBytes).copyMemory(from: row(y), byteCount: rowBytes)
                }
            }
            return makeCGImage(data, width: width, height: count)
        }
    }

    /// A small preview of the image so far (nearest-neighbour; cheap enough to call often).
    /// With `tailAspect`, only the bottom part with that height/width ratio is returned.
    func makePreview(width previewWidth: Int, tailAspect: Double? = nil) -> CGImage? {
        let pw = max(1, min(previewWidth, width))
        let scale = Double(pw) / Double(width)
        return withOutputRows { count, row in
            let fullHeight = max(1, Int(Double(count) * scale))
            var ph = fullHeight
            if let tailAspect { ph = min(fullHeight, max(1, Int(Double(pw) * tailAspect))) }
            let skip = fullHeight - ph
            var data = Data(count: pw * ph * 4)
            data.withUnsafeMutableBytes { out in
                let dst = out.baseAddress!.assumingMemoryBound(to: UInt32.self)
                for py in 0..<ph {
                    let sy = min(count - 1, Int(Double(py + skip) / scale))
                    let src = row(sy).assumingMemoryBound(to: UInt32.self)
                    for px in 0..<pw {
                        dst[py * pw + px] = src[min(width - 1, Int(Double(px) / scale))]
                    }
                }
            }
            return makeCGImage(data, width: pw, height: ph)
        }
    }

    private func makeCGImage(_ data: Data, width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
