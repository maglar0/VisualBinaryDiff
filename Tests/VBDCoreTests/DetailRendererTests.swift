import XCTest
@testable import VBDCore

final class DetailRendererTests: XCTestCase {
    private func makeFile(_ bytes: [UInt8], name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vbd-detail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func pixelForBin(_ bin: Int, width: Int) -> Int {
        for x in 0..<width {
            let s = (x * 256) / width
            var e = ((x + 1) * 256) / width
            if e <= s { e = s + 1 }
            if bin >= s && bin < min(256, e) { return x }
        }
        return 0
    }

    private func pixel(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
    }

    func testBrightnessLookupMatchesFormula() {
        XCTAssertEqual(brightnessLookup[0], 230.0, accuracy: 0.001)
        XCTAssertEqual(brightnessLookup[65535], 0.0, accuracy: 0.001)
        let n = 256
        let expected = 230.0 * (1.0 - log2(1.0 + Double(n)) / 16.0)
        XCTAssertEqual(Double(brightnessLookup[n]), expected, accuracy: 0.001)
    }

    func testOnePixelLinePerByteShowsByteDotsAndMutedRedDifferences() throws {
        let leftBytes: [UInt8] = [0, 1, 2, 3, 4]
        let rightBytes: [UInt8] = [0, 1, 9, 3, 4]
        let leftURL = try makeFile(leftBytes, name: "left.bin")
        let rightURL = try makeFile(rightBytes, name: "right.bin")
        let reader = ReadCoordinator()
        let left = try FileSession(url: leftURL, slot: 0, coordinator: reader)
        let right = try FileSession(url: rightURL, slot: 1, coordinator: reader)
        XCTAssertTrue(left.waitUntilFinished(timeout: 10))
        XCTAssertTrue(right.waitUntilFinished(timeout: 10))

        let width = 300
        let height = 5
        let signature = DetailSignature(leftID: left.id,
                                        rightID: right.id,
                                        leftSize: Int64(leftBytes.count),
                                        rightSize: Int64(rightBytes.count),
                                        scrollByte: 0,
                                        bytesPerPixel: 1.0,
                                        paneWidth: width,
                                        height: height,
                                        showDiff: true)
        let result = renderDetail(DetailRequest(generation: 1, signature: signature, left: left, right: right))
        XCTAssertEqual(result.width, width)
        XCTAssertEqual(result.height, height)
        XCTAssertEqual(result.leftPixels.count, width * height * 4)

        for y in 0..<height where y != 2 {
            // Equal byte: a black dot at the byte's value column, light grey elsewhere.
            let dotX = pixelForBin(Int(leftBytes[y]), width: width)
            let dot = pixel(result.leftPixels, width: width, x: dotX, y: y)
            XCTAssertLessThanOrEqual(dot.r, 1, "row \(y) dot should be black")
            XCTAssertEqual(dot.r, dot.g)
            XCTAssertEqual(dot.g, dot.b)
            let otherX = pixelForBin((Int(leftBytes[y]) + 40) & 0xff, width: width)
            let other = pixel(result.leftPixels, width: width, x: otherX, y: y)
            XCTAssertEqual(other.r, 230, "row \(y) background should be light grey")
            XCTAssertEqual(other.r, other.g)
            XCTAssertEqual(other.g, other.b)
            XCTAssertEqual(dot.a, 255)
        }

        // The differing row (byte 2 vs 9) is red-tinted while its black byte
        // dot remains black, preserving the pattern underneath the tint.
        for (pixels, value) in [(result.leftPixels, Int(leftBytes[2])), (result.rightPixels, Int(rightBytes[2]))] {
            let dotX = pixelForBin(value, width: width)
            let dot = pixel(pixels, width: width, x: dotX, y: 2)
            XCTAssertLessThanOrEqual(dot.r, 1, "dark dot should remain dark under the tint")
            XCTAssertLessThanOrEqual(dot.g, 1)
            XCTAssertLessThanOrEqual(dot.b, 1)
            let bgX = pixelForBin(value == 0 ? 100 : 0, width: width)
            let bg = pixel(pixels, width: width, x: bgX, y: 2)
            XCTAssertEqual(bg.r, 230, "red channel of the gray background is preserved")
            XCTAssertGreaterThan(bg.r, bg.g, "differing line background should be red-tinted")
            XCTAssertGreaterThan(bg.r, bg.b)
            XCTAssertLessThan(bg.g, 230)
            XCTAssertGreaterThan(bg.r - dot.r, 200, "pattern contrast should remain visible")
        }
    }

    func testScrollOffsetAndSliceHistogram() throws {
        // Two bytes per pixel line: left = [0,1, 2,3], right identical.
        let a: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7]
        let url = try makeFile(a, name: "same.bin")
        let reader = ReadCoordinator()
        let left = try FileSession(url: url, slot: 0, coordinator: reader)
        XCTAssertTrue(left.waitUntilFinished(timeout: 10))
        let width = 300
        let signature = DetailSignature(leftID: left.id,
                                        rightID: nil,
                                        leftSize: Int64(a.count),
                                        rightSize: 0,
                                        scrollByte: 4,
                                        bytesPerPixel: 2.0,
                                        paneWidth: width,
                                        height: 2,
                                        showDiff: false)
        let result = renderDetail(DetailRequest(generation: 1, signature: signature, left: left, right: nil))
        // Row 0 = bytes [4,5]; each gets a dark dot (count 1 normalized to a 64K block -> 32768).
        let expected = brightnessLookup[32768]
        for bin in [4, 5] {
            let p = pixel(result.leftPixels, width: width, x: pixelForBin(bin, width: width), y: 0)
            XCTAssertEqual(Double(p.r), Double(expected), accuracy: 1.0)
            XCTAssertEqual(p.r, p.g)
        }
        let background = pixel(result.leftPixels, width: width, x: pixelForBin(100, width: width), y: 0)
        XCTAssertEqual(background.r, 230)
        // Row 1 = bytes [6,7].
        let p6 = pixel(result.leftPixels, width: width, x: pixelForBin(6, width: width), y: 1)
        XCTAssertEqual(Double(p6.r), Double(expected), accuracy: 1.0)
    }

    func testSubByteZoomRepeatsBytesAndMissingBytesAreDifferences() throws {
        let leftBytes: [UInt8] = [10, 11, 12]
        let rightBytes: [UInt8] = [10, 99, 12, 13, 14]
        let leftURL = try makeFile(leftBytes, name: "left.bin")
        let rightURL = try makeFile(rightBytes, name: "right.bin")
        let reader = ReadCoordinator()
        let left = try FileSession(url: leftURL, slot: 0, coordinator: reader)
        let right = try FileSession(url: rightURL, slot: 1, coordinator: reader)
        XCTAssertTrue(left.waitUntilFinished(timeout: 10))
        XCTAssertTrue(right.waitUntilFinished(timeout: 10))
        let width = 300
        // Half a pixel per byte: two lines show byte 0, then two lines show byte 1, etc.
        let signature = DetailSignature(leftID: left.id,
                                        rightID: right.id,
                                        leftSize: Int64(leftBytes.count),
                                        rightSize: Int64(rightBytes.count),
                                        scrollByte: 0,
                                        bytesPerPixel: 0.5,
                                        paneWidth: width,
                                        height: 10,
                                        showDiff: true)
        let result = renderDetail(DetailRequest(generation: 1, signature: signature, left: left, right: right))
        let dot0 = pixel(result.leftPixels, width: width, x: pixelForBin(10, width: width), y: 0)
        let dot0again = pixel(result.leftPixels, width: width, x: pixelForBin(10, width: width), y: 1)
        XCTAssertLessThanOrEqual(dot0.r, 1)
        XCTAssertEqual(dot0.r, dot0again.r)
        XCTAssertEqual(dot0.g, dot0again.g)

        // Byte 1 (rows 2 and 3) differs: 11 vs 99. The dark dot stays dark
        // while the row background is red-tinted.
        let diffRow = pixel(result.leftPixels, width: width, x: pixelForBin(11, width: width), y: 2)
        XCTAssertLessThanOrEqual(diffRow.r, 1)
        let diffBg = pixel(result.leftPixels, width: width, x: pixelForBin(0, width: width), y: 2)
        XCTAssertEqual(diffBg.r, 230)
        XCTAssertGreaterThan(diffBg.r, diffBg.g)
        XCTAssertGreaterThan(diffBg.r, diffBg.b)

        // Left file ends after 3 bytes: rows 6..9 have no data in the left pane.
        let missing = pixel(result.leftPixels, width: width, x: pixelForBin(13, width: width), y: 6)
        XCTAssertEqual(missing.r, 248)
        XCTAssertEqual(missing.g, 248)
        XCTAssertEqual(missing.b, 250)
        // The right pane has extra data there: the dark dot stays dark while
        // the row background is lightly blue-tinted.
        let rightExtra = pixel(result.rightPixels, width: width, x: pixelForBin(13, width: width), y: 6)
        XCTAssertLessThanOrEqual(rightExtra.b, 1)
        let extraBg = pixel(result.rightPixels, width: width, x: pixelForBin(0, width: width), y: 6)
        XCTAssertEqual(extraBg.b, 230, "blue channel of the gray background is preserved")
        XCTAssertGreaterThan(extraBg.b, extraBg.g)
        XCTAssertGreaterThan(extraBg.g, extraBg.r)
    }
}
