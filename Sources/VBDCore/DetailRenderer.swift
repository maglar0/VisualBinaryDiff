import Foundation

// Changed and additional regions are marked with luminance-preserving tints:
// the red channel of the gray pattern is kept, while green/blue are scaled.
// Dark peaks stay dark and light areas become red/blue tinted, so the
// byte-distribution pattern remains visible underneath the overlay.
// Bright red is reserved for errors elsewhere.
private let detailChangedR = 1.00
private let detailChangedG = 0.28
private let detailChangedB = 0.25
private let detailAdditionalR = 0.55
private let detailAdditionalG = 0.72
private let detailAdditionalB = 1.00
// Solid muted-red markers drawn in the margins beside changed lines.
private let detailIndicatorR: UInt8 = 217
private let detailIndicatorG: UInt8 = 64
private let detailIndicatorB: UInt8 = 64


public struct DetailSignature: Equatable, Sendable {
    public let leftID: UUID?
    public let rightID: UUID?
    public let leftSize: Int64
    public let rightSize: Int64
    public let scrollByte: Int64
    public let bytesPerPixel: Double
    public let paneWidth: Int
    public let height: Int
    public let showDiff: Bool
    /// Background used where no file bytes cover a pixel (adapts to the
    /// system light/dark appearance).
    public let backgroundRed: UInt8
    public let backgroundGreen: UInt8
    public let backgroundBlue: UInt8
    /// Margin around the heatmap content, in pixels, and the outer gap left by
    /// the red margin markers.
    public let contentMarginX: Int
    public let contentMarginY: Int
    public let indicatorInset: Int
    /// Color outside the content rectangle (normally the window background).
    public let marginBackgroundRed: UInt8
    public let marginBackgroundGreen: UInt8
    public let marginBackgroundBlue: UInt8

    public init(leftID: UUID?, rightID: UUID?, leftSize: Int64, rightSize: Int64,
                scrollByte: Int64, bytesPerPixel: Double, paneWidth: Int, height: Int, showDiff: Bool,
                backgroundRed: UInt8 = 248, backgroundGreen: UInt8 = 248, backgroundBlue: UInt8 = 250,
                contentMarginX: Int = 0, contentMarginY: Int = 0, indicatorInset: Int = 0,
                marginBackgroundRed: UInt8 = 248, marginBackgroundGreen: UInt8 = 248, marginBackgroundBlue: UInt8 = 250) {
        self.leftID = leftID
        self.rightID = rightID
        self.leftSize = leftSize
        self.rightSize = rightSize
        self.scrollByte = scrollByte
        self.bytesPerPixel = bytesPerPixel
        self.paneWidth = paneWidth
        self.height = height
        self.showDiff = showDiff
        self.backgroundRed = backgroundRed
        self.backgroundGreen = backgroundGreen
        self.backgroundBlue = backgroundBlue
        self.contentMarginX = contentMarginX
        self.contentMarginY = contentMarginY
        self.indicatorInset = indicatorInset
        self.marginBackgroundRed = marginBackgroundRed
        self.marginBackgroundGreen = marginBackgroundGreen
        self.marginBackgroundBlue = marginBackgroundBlue
    }
}

public struct DetailRequest {
    public let generation: Int
    public let signature: DetailSignature
    public let left: FileSession?
    public let right: FileSession?
    /// A single-pane renderer can request just its own pane; the other
    /// pixel buffer is returned empty.
    public let renderLeft: Bool
    public let renderRight: Bool

    public init(generation: Int, signature: DetailSignature, left: FileSession?, right: FileSession?,
                renderLeft: Bool = true, renderRight: Bool = true) {
        self.generation = generation
        self.signature = signature
        self.left = left
        self.right = right
        self.renderLeft = renderLeft
        self.renderRight = renderRight
    }
}

public struct DetailResult {
    public let generation: Int
    public let signature: DetailSignature
    public let width: Int
    public let height: Int
    public let leftPixels: [UInt8]
    public let rightPixels: [UInt8]
}

/// brightness(n) = 230 * (1 - log2(1 + n) / 16), for n = 0...65535.
public let brightnessLookup: [Float] = (0...65535).map { n in
    Float(230.0 * (1.0 - log2(1.0 + Double(n)) / 16.0))
}

/// Renders the byte-level ("detail") view for both panes.
///
/// This is used whenever one 64 KiB block spans more than one physical pixel
/// line (`bytesPerPixel < 65536`). Each pixel line corresponds to the byte
/// slice `[floor(y * bytesPerPixel), floor((y + 1) * bytesPerPixel))` of the
/// world byte coordinates, so a single byte per line is reached at maximum
/// zoom. For every line we build the 256-value histogram of that slice and
/// convert each bin's frequency into a 64 KiB-block-equivalent count before
/// applying the same brightness curve as the overview. That makes the
/// transition from the block view to the byte view continuous and keeps a
/// single byte visible as a dark dot in its column.
///
/// Differences are found by comparing the actual bytes of the two files at the
/// same world offsets. Changed bytes use muted red at 26–78 % opacity;
/// additional bytes (present only in the longer file) use muted blue at a
/// much lighter 12–32 % opacity so extra regions stay subtle.
public func renderDetail(_ request: DetailRequest) -> DetailResult {
    let signature = request.signature
    let width = max(1, signature.paneWidth)
    let height = max(1, signature.height)
    let marginX = min(max(0, signature.contentMarginX), (width - 1) / 2)
    let marginY = min(max(0, signature.contentMarginY), (height - 1) / 2)
    let contentWidth = max(1, width - 2 * marginX)
    let contentHeight = max(1, height - 2 * marginY)
    let pixelCount = width * height * 4
    let renderLeft = request.renderLeft
    let renderRight = request.renderRight
    var leftPixels = renderLeft ? [UInt8](repeating: 0, count: pixelCount) : []
    var rightPixels = renderRight ? [UInt8](repeating: 0, count: pixelCount) : []
    var leftChangedRows = [Bool](repeating: false, count: contentHeight)
    var rightChangedRows = [Bool](repeating: false, count: contentHeight)

    func fillBackground(_ pixels: inout [UInt8], red: UInt8, green: UInt8, blue: UInt8) {
        guard !pixels.isEmpty else { return }
        let count = pixels.count / 4
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var index = 0
            for _ in 0..<count {
                base[index] = red
                base[index + 1] = green
                base[index + 2] = blue
                base[index + 3] = 255
                index += 4
            }
        }
    }
    fillBackground(&leftPixels,
                   red: signature.marginBackgroundRed,
                   green: signature.marginBackgroundGreen,
                   blue: signature.marginBackgroundBlue)
    fillBackground(&rightPixels,
                   red: signature.marginBackgroundRed,
                   green: signature.marginBackgroundGreen,
                   blue: signature.marginBackgroundBlue)

    let leftMap = request.left?.mappedBytes()
    let rightMap = request.right?.mappedBytes()
    let leftBase = leftMap?.pointer.assumingMemoryBound(to: UInt8.self)
    let rightBase = rightMap?.pointer.assumingMemoryBound(to: UInt8.self)
    let leftSize = signature.leftSize
    let rightSize = signature.rightSize
    let scroll = signature.scrollByte
    let bpp = signature.bytesPerPixel
    let showDiff = signature.showDiff
    let subByte = bpp < 1.0

    // Precompute the byte-value bin range shown by each content pixel column.
    var binStart = [Int](repeating: 0, count: contentWidth)
    var binEnd = [Int](repeating: 0, count: contentWidth)
    for px in 0..<contentWidth {
        let s = (px * 256) / contentWidth
        var e = ((px + 1) * 256) / contentWidth
        if e <= s { e = s + 1 }
        binStart[px] = min(255, s)
        binEnd[px] = min(256, e)
    }

    let histL = UnsafeMutablePointer<UInt32>.allocate(capacity: 256)
    let histR = UnsafeMutablePointer<UInt32>.allocate(capacity: 256)
    let binBrightness = UnsafeMutablePointer<Float>.allocate(capacity: 256)
    memset(histL, 0, 256 * MemoryLayout<UInt32>.stride)
    memset(histR, 0, 256 * MemoryLayout<UInt32>.stride)
    defer {
        histL.deallocate()
        histR.deallocate()
        binBrightness.deallocate()
    }

    leftPixels.withUnsafeMutableBufferPointer { leftBuffer in
        rightPixels.withUnsafeMutableBufferPointer { rightBuffer in
            let leftOut = leftBuffer.baseAddress
            let rightOut = rightBuffer.baseAddress
            let lut = brightnessLookup

            for y in 0..<contentHeight {
                let screenY = marginY + y
                let rowOffset = (screenY * width + marginX) * 4
                var validLeftLen = 0
                var validRightLen = 0
                var changedLeft = 0
                var changedRight = 0
                var additionalLeft = 0
                var additionalRight = 0

                if subByte {
                    let index = scroll + Int64(floor(Double(y) * bpp))
                    var leftValid = false
                    var rightValid = false
                    var leftByte: UInt8 = 0
                    var rightByte: UInt8 = 0
                    if let base = leftBase, index >= 0, index < leftSize {
                        leftByte = base[Int(index)]
                        leftValid = true
                    }
                    if let base = rightBase, index >= 0, index < rightSize {
                        rightByte = base[Int(index)]
                        rightValid = true
                    }
                    if leftValid {
                        validLeftLen = 1
                        if renderLeft { histL[Int(leftByte)] = 1 }
                    }
                    if rightValid {
                        validRightLen = 1
                        if renderRight { histR[Int(rightByte)] = 1 }
                    }
                    if showDiff {
                        if leftValid && rightValid {
                            if leftByte != rightByte { changedLeft = 1; changedRight = 1 }
                        } else if leftValid {
                            additionalLeft = 1
                        } else if rightValid {
                            additionalRight = 1
                        }
                    }
                } else {
                    let worldStart = scroll + Int64(floor(Double(y) * bpp))
                    var worldEnd = scroll + Int64(floor(Double(y + 1) * bpp))
                    if worldEnd <= worldStart { worldEnd = worldStart + 1 }

                    let ls = max(worldStart, 0)
                    let le = min(worldEnd, leftSize)
                    let rs = max(worldStart, 0)
                    let re = min(worldEnd, rightSize)
                    let hasLeft = le > ls && leftBase != nil
                    let hasRight = re > rs && rightBase != nil
                    if hasLeft { validLeftLen = Int(le - ls) }
                    if hasRight { validRightLen = Int(re - rs) }

                    if renderLeft, hasLeft, let base = leftBase {
                        var i = Int(ls)
                        let e = Int(le)
                        while i < e {
                            histL[Int(base[i])] += 1
                            i += 1
                        }
                    }
                    if renderRight, hasRight, let base = rightBase {
                        var i = Int(rs)
                        let e = Int(re)
                        while i < e {
                            histR[Int(base[i])] += 1
                            i += 1
                        }
                    }

                    if showDiff {
                        let ovStart = max(ls, rs)
                        let ovEnd = min(le, re)
                        if let lb = leftBase, let rb = rightBase, ovEnd > ovStart {
                            var o = Int(ovStart)
                            let oe = Int(ovEnd)
                            var mismatches = 0
                            while o < oe {
                                if lb[o] != rb[o] { mismatches += 1 }
                                o += 1
                            }
                            changedLeft += mismatches
                            changedRight += mismatches
                            let overlapLen = Int(ovEnd - ovStart)
                            additionalLeft += max(0, validLeftLen - overlapLen)
                            additionalRight += max(0, validRightLen - overlapLen)
                        } else {
                            // Bytes that exist on only one side are additional
                            // data, not a changed byte pair.
                            additionalLeft += validLeftLen
                            additionalRight += validRightLen
                        }
                    }
                }

                if renderLeft {
                    leftChangedRows[y] = changedLeft > 0
                }
                if renderRight {
                    rightChangedRows[y] = changedRight > 0
                }
                if renderLeft, let leftOut = leftOut {
                    writeDetailRow(destination: leftOut + rowOffset,
                                   hist: histL,
                                   validLen: validLeftLen,
                                   changedCount: changedLeft,
                                   additionalCount: additionalLeft,
                                   showDiff: showDiff,
                                   width: contentWidth,
                                   binStart: binStart,
                                   binEnd: binEnd,
                                   binBrightness: binBrightness,
                                   lut: lut,
                                   backgroundRed: signature.backgroundRed,
                                   backgroundGreen: signature.backgroundGreen,
                                   backgroundBlue: signature.backgroundBlue)
                }
                if renderRight, let rightOut = rightOut {
                    writeDetailRow(destination: rightOut + rowOffset,
                                   hist: histR,
                                   validLen: validRightLen,
                                   changedCount: changedRight,
                                   additionalCount: additionalRight,
                                   showDiff: showDiff,
                                   width: contentWidth,
                                   binStart: binStart,
                                   binEnd: binEnd,
                                   binBrightness: binBrightness,
                                   lut: lut,
                                   backgroundRed: signature.backgroundRed,
                                   backgroundGreen: signature.backgroundGreen,
                                   backgroundBlue: signature.backgroundBlue)
                }

                // Zero only after both rows were written (by then every bin was consumed).
                memset(histL, 0, 256 * MemoryLayout<UInt32>.stride)
                memset(histR, 0, 256 * MemoryLayout<UInt32>.stride)
            }
        }
    }

    func drawIndicators(_ pixels: inout [UInt8], changedRows: [Bool]) {
        guard !pixels.isEmpty, width > 0, height > 0 else { return }
        let spanStart = min(max(signature.indicatorInset, 0), width)
        let spanEnd = max(spanStart, width - max(signature.indicatorInset, 0))
        let leftEnd = min(max(marginX, 0), width)
        let rightStart = max(width - marginX, 0)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            func fillRow(_ y: Int, _ x0: Int, _ x1: Int) {
                let start = max(0, x0)
                let end = min(width, x1)
                guard y >= 0, y < height, end > start else { return }
                var index = (y * width + start) * 4
                for _ in start..<end {
                    base[index] = detailIndicatorR
                    base[index + 1] = detailIndicatorG
                    base[index + 2] = detailIndicatorB
                    base[index + 3] = 255
                    index += 4
                }
            }
            for cy in 0..<contentHeight {
                let actual = changedRows[cy]
                let previous = cy > 0 ? changedRows[cy - 1] : false
                let next = cy + 1 < contentHeight ? changedRows[cy + 1] : false
                guard actual || previous || next else { continue }
                let y = marginY + cy
                fillRow(y, spanStart, leftEnd)
                fillRow(y, rightStart, spanEnd)
            }
            if contentHeight > 0 && changedRows[0] {
                fillRow(marginY - 1, spanStart, spanEnd)
            }
            if contentHeight > 0 && changedRows[contentHeight - 1] {
                fillRow(marginY + contentHeight, spanStart, spanEnd)
            }
        }
    }
    if renderLeft { drawIndicators(&leftPixels, changedRows: leftChangedRows) }
    if renderRight { drawIndicators(&rightPixels, changedRows: rightChangedRows) }

    return DetailResult(generation: request.generation,
                        signature: signature,
                        width: width,
                        height: height,
                        leftPixels: leftPixels,
                        rightPixels: rightPixels)
}

private func opacityFor(count: Int, validLen: Int) -> Float {
    guard count > 0 else { return 0 }
    if validLen <= 1 { return 0.26 }
    let c = Float(count)
    let k = Float(validLen)
    return min(0.78, 0.26 + 0.52 * max(0, (c - 1) / (k - 1)))
}

/// Additional data is intentionally much more transparent than changed data.
private func additionalOpacityFor(count: Int, validLen: Int) -> Float {
    guard count > 0 else { return 0 }
    if validLen <= 1 { return 0.12 }
    let c = Float(count)
    let k = Float(validLen)
    return min(0.32, 0.12 + 0.20 * max(0, (c - 1) / (k - 1)))
}

private func writeDetailRow(destination: UnsafeMutablePointer<UInt8>,
                            hist: UnsafeMutablePointer<UInt32>,
                            validLen: Int,
                            changedCount: Int,
                            additionalCount: Int,
                            showDiff: Bool,
                            width: Int,
                            binStart: [Int],
                            binEnd: [Int],
                            binBrightness: UnsafeMutablePointer<Float>,
                            lut: [Float],
                            backgroundRed: UInt8,
                            backgroundGreen: UInt8,
                            backgroundBlue: UInt8) {
    if validLen <= 0 {
        var p = destination
        for _ in 0..<width {
            p[0] = backgroundRed
            p[1] = backgroundGreen
            p[2] = backgroundBlue
            p[3] = 255
            p += 4
        }
        return
    }

    let len64 = UInt64(validLen)
    for v in 0..<256 {
        let count = UInt64(hist[v])
        if count == 0 {
            binBrightness[v] = 230.0
        } else {
            var normalized = (count * 65536 + len64 / 2) / len64
            if normalized > 65535 { normalized = 65535 }
            binBrightness[v] = lut[Int(normalized)]
        }
    }

    let additionalOpacity: Float = showDiff ? additionalOpacityFor(count: additionalCount, validLen: validLen) : 0
    let changedOpacity: Float = showDiff ? opacityFor(count: changedCount, validLen: validLen) : 0

    var p = destination
    if additionalOpacity > 0 || changedOpacity > 0 {
        // Blend toward a tinted copy of the gray value rather than toward a
        // flat color, preserving local contrast and the distribution pattern.
        let addR = 1.0 - additionalOpacity * (1.0 - Float(detailAdditionalR))
        let addG = 1.0 - additionalOpacity * (1.0 - Float(detailAdditionalG))
        let addB = 1.0 - additionalOpacity * (1.0 - Float(detailAdditionalB))
        let chR = 1.0 - changedOpacity * (1.0 - Float(detailChangedR))
        let chG = 1.0 - changedOpacity * (1.0 - Float(detailChangedG))
        let chB = 1.0 - changedOpacity * (1.0 - Float(detailChangedB))
        for px in 0..<width {
            let start = binStart[px]
            let end = binEnd[px]
            var sum: Float = 0
            var i = start
            while i < end {
                sum += binBrightness[i]
                i += 1
            }
            let grey = sum / Float(end - start)
            let rr = grey * addR * chR
            let gg = grey * addG * chG
            let bb = grey * addB * chB
            p[0] = UInt8(max(0, min(255, Int(rr.rounded()))))
            p[1] = UInt8(max(0, min(255, Int(gg.rounded()))))
            p[2] = UInt8(max(0, min(255, Int(bb.rounded()))))
            p[3] = 255
            p += 4
        }
    } else {
        for px in 0..<width {
            let start = binStart[px]
            let end = binEnd[px]
            var sum: Float = 0
            var i = start
            while i < end {
                sum += binBrightness[i]
                i += 1
            }
            let avg = sum / Float(end - start)
            let v = UInt8(max(0, min(255, Int(avg.rounded()))))
            p[0] = v
            p[1] = v
            p[2] = v
            p[3] = 255
            p += 4
        }
    }
}
