import Foundation

private let detailRedR = 230.0 / 255.0
private let detailRedG = 35.0 / 255.0
private let detailRedB = 35.0 / 255.0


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

    public init(leftID: UUID?, rightID: UUID?, leftSize: Int64, rightSize: Int64,
                scrollByte: Int64, bytesPerPixel: Double, paneWidth: Int, height: Int, showDiff: Bool) {
        self.leftID = leftID
        self.rightID = rightID
        self.leftSize = leftSize
        self.rightSize = rightSize
        self.scrollByte = scrollByte
        self.bytesPerPixel = bytesPerPixel
        self.paneWidth = paneWidth
        self.height = height
        self.showDiff = showDiff
    }
}

public struct DetailRequest {
    public let generation: Int
    public let signature: DetailSignature
    public let left: FileSession?
    public let right: FileSession?

    public init(generation: Int, signature: DetailSignature, left: FileSession?, right: FileSession?) {
        self.generation = generation
        self.signature = signature
        self.left = left
        self.right = right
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
/// same world offsets (a missing byte on the shorter side counts as a
/// difference). Opacity follows the same rule as the overview: one differing
/// byte out of a line gets 30 %, all differing gets 85 %.
public func renderDetail(_ request: DetailRequest) -> DetailResult {
    let signature = request.signature
    let width = max(1, signature.paneWidth)
    let height = max(1, signature.height)
    let pixelCount = width * height * 4
    var leftPixels = [UInt8](repeating: 0, count: pixelCount)
    var rightPixels = [UInt8](repeating: 0, count: pixelCount)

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

    // Precompute the byte-value bin range shown by each output pixel column.
    var binStart = [Int](repeating: 0, count: width)
    var binEnd = [Int](repeating: 0, count: width)
    for px in 0..<width {
        let s = (px * 256) / width
        var e = ((px + 1) * 256) / width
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
            let leftOut = leftBuffer.baseAddress!
            let rightOut = rightBuffer.baseAddress!
            let rowBytes = width * 4
            let lut = brightnessLookup

            for y in 0..<height {
                let rowOffset = y * rowBytes
                var validLeftLen = 0
                var validRightLen = 0
                var diffLeft = 0
                var diffRight = 0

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
                        histL[Int(leftByte)] = 1
                    }
                    if rightValid {
                        validRightLen = 1
                        histR[Int(rightByte)] = 1
                    }
                    if showDiff {
                        if leftValid && rightValid {
                            if leftByte != rightByte { diffLeft = 1; diffRight = 1 }
                        } else if leftValid {
                            diffLeft = 1
                        } else if rightValid {
                            diffRight = 1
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

                    if hasLeft, let base = leftBase {
                        var i = Int(ls)
                        let e = Int(le)
                        while i < e {
                            histL[Int(base[i])] += 1
                            i += 1
                        }
                    }
                    if hasRight, let base = rightBase {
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
                            diffLeft += mismatches
                            diffRight += mismatches
                            let overlapLen = Int(ovEnd - ovStart)
                            diffLeft += max(0, validLeftLen - overlapLen)
                            diffRight += max(0, validRightLen - overlapLen)
                        } else {
                            diffLeft += validLeftLen
                            diffRight += validRightLen
                        }
                    }
                }

                writeDetailRow(destination: leftOut + rowOffset,
                               hist: histL,
                               validLen: validLeftLen,
                               diffCount: diffLeft,
                               showDiff: showDiff,
                               width: width,
                               binStart: binStart,
                               binEnd: binEnd,
                               binBrightness: binBrightness,
                               lut: lut)
                writeDetailRow(destination: rightOut + rowOffset,
                               hist: histR,
                               validLen: validRightLen,
                               diffCount: diffRight,
                               showDiff: showDiff,
                               width: width,
                               binStart: binStart,
                               binEnd: binEnd,
                               binBrightness: binBrightness,
                               lut: lut)

                // Zero only after both rows were written (by then every bin was consumed).
                memset(histL, 0, 256 * MemoryLayout<UInt32>.stride)
                memset(histR, 0, 256 * MemoryLayout<UInt32>.stride)
            }
        }
    }

    return DetailResult(generation: request.generation,
                        signature: signature,
                        width: width,
                        height: height,
                        leftPixels: leftPixels,
                        rightPixels: rightPixels)
}

private func writeDetailRow(destination: UnsafeMutablePointer<UInt8>,
                            hist: UnsafeMutablePointer<UInt32>,
                            validLen: Int,
                            diffCount: Int,
                            showDiff: Bool,
                            width: Int,
                            binStart: [Int],
                            binEnd: [Int],
                            binBrightness: UnsafeMutablePointer<Float>,
                            lut: [Float]) {
    if validLen <= 0 {
        var p = destination
        for _ in 0..<width {
            p[0] = 248
            p[1] = 248
            p[2] = 250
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

    var opacity: Float = 0
    if showDiff && diffCount > 0 {
        if validLen <= 1 {
            opacity = 0.30
        } else {
            let c = Float(diffCount)
            let k = Float(validLen)
            opacity = min(0.85, 0.30 + 0.55 * max(0, (c - 1) / (k - 1)))
        }
    }

    var p = destination
    if opacity > 0 {
        let keep = 1.0 - opacity
        let r = Float(detailRedR) * 255.0 * opacity
        let g = Float(detailRedG) * 255.0 * opacity
        let b = Float(detailRedB) * 255.0 * opacity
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
            let rr = avg * keep + r
            let gg = avg * keep + g
            let bb = avg * keep + b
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
