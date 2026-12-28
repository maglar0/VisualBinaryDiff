import XCTest
@testable import VBDCore

final class FileComparerTests: XCTestCase {
    private func makeSession(bytes: [UInt8], slot: Int, coordinator: ReadCoordinator = ReadCoordinator()) throws -> FileSession {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vbd-compare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("f\(slot).bin")
        try Data(bytes).write(to: url)
        let session = try FileSession(url: url, slot: slot, coordinator: coordinator)
        XCTAssertTrue(session.waitUntilFinished(timeout: 30))
        return session
    }

    func testIdenticalFiles() throws {
        let bytes = [UInt8]((0..<100_000).map { UInt8(($0 * 13) & 0xff) })
        let left = try makeSession(bytes: bytes, slot: 0)
        let right = try makeSession(bytes: bytes, slot: 1)
        XCTAssertEqual(FileComparer.relation(left: left, right: right), .identical)
    }

    func testDifferentEqualSizedFiles() throws {
        var bytes = [UInt8](repeating: 7, count: 70_000)
        bytes[69_999] = 8
        let left = try makeSession(bytes: bytes, slot: 0)
        let right = try makeSession(bytes: [UInt8](repeating: 7, count: 70_000), slot: 1)
        XCTAssertEqual(FileComparer.relation(left: left, right: right), .different)
    }

    func testSmallerFileIsFullBlockAlignedPrefix() throws {
        let block = BlockStore.blockSize
        let prefix = [UInt8](repeating: 0x2A, count: 2 * block)
        let larger = prefix + [UInt8](repeating: 0x2B, count: 3 * block)
        let left = try makeSession(bytes: larger, slot: 0)
        let right = try makeSession(bytes: prefix, slot: 1)
        XCTAssertEqual(FileComparer.relation(left: left, right: right), .prefixMatch(extraBytes: Int64(3 * block)))
    }

    func testSmallerFileWithPartialLastBlockIsPrefix() throws {
        let shared = [UInt8]((0..<100_000).map { UInt8(($0 * 7 + 3) & 0xff) })
        let larger = shared + [UInt8](repeating: 0xEE, count: 50_000)
        let left = try makeSession(bytes: shared, slot: 0)
        let right = try makeSession(bytes: larger, slot: 1)
        // The smaller file's partial last block has a different block hash from
        // the larger file's full block, so this requires the byte comparison.
        XCTAssertNotEqual(FileComparer.relation(left: left, right: right), .different)
        XCTAssertEqual(FileComparer.relation(left: left, right: right), .prefixMatch(extraBytes: 50_000))
    }

    func testPartialLastBlockDifferenceIsNotPrefix() throws {
        var shared = [UInt8]((0..<100_000).map { UInt8(($0 * 7 + 3) & 0xff) })
        let larger = shared + [UInt8](repeating: 0xEE, count: 50_000)
        shared[shared.count - 1] ^= 0xFF
        let left = try makeSession(bytes: shared, slot: 0)
        let right = try makeSession(bytes: larger, slot: 1)
        XCTAssertEqual(FileComparer.relation(left: left, right: right), .different)
    }

    func testEmptySmallerFileIsPrefix() throws {
        let left = try makeSession(bytes: [], slot: 0)
        let right = try makeSession(bytes: [1, 2, 3, 4], slot: 1)
        XCTAssertEqual(FileComparer.relation(left: left, right: right), .prefixMatch(extraBytes: 4))
        let left2 = try makeSession(bytes: [], slot: 0)
        let right2 = try makeSession(bytes: [], slot: 1)
        XCTAssertEqual(FileComparer.relation(left: left2, right: right2), .identical)
    }
}
