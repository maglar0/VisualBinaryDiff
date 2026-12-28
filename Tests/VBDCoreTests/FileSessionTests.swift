import XCTest
import CryptoKit
@testable import VBDCore

final class FileSessionTests: XCTestCase {
    private func temporaryFile(named name: String, bytes: [UInt8]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vbd-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func runSession(url: URL, slot: Int, coordinator: ReadCoordinator) throws -> (FileSession, SessionInfo) {
        let session = try FileSession(url: url, slot: slot, coordinator: coordinator)
        XCTAssertTrue(session.waitUntilFinished(timeout: 30), "session did not finish")
        return (session, session.snapshot())
    }

    func testEmptyFile() throws {
        let url = try temporaryFile(named: "empty.bin", bytes: [])
        let coordinator = ReadCoordinator()
        let (_, info) = try runSession(url: url, slot: 0, coordinator: coordinator)
        XCTAssertEqual(info.state, .complete)
        XCTAssertEqual(info.blockCount, 0)
        XCTAssertEqual(info.size, 0)
        XCTAssertEqual(info.sha256Hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testSmallFileHashesAndCounts() throws {
        let bytes: [UInt8] = Array("hello, visual binary diff".utf8)
        let url = try temporaryFile(named: "hello.txt", bytes: bytes)
        let coordinator = ReadCoordinator()
        let (session, info) = try runSession(url: url, slot: 0, coordinator: coordinator)
        XCTAssertEqual(info.state, .complete)
        XCTAssertEqual(info.blockCount, 1)
        XCTAssertEqual(info.sha256Hex, hex(SHA256.hash(data: Data(bytes))))
        XCTAssertEqual(info.displayCompleted, 1)

        let store = session.store
        let counts = store.counts(level: 0, node: 0)
        var expected = [UInt16](repeating: 0, count: 256)
        for b in bytes { expected[Int(b)] += 1 }
        for v in 0..<256 { XCTAssertEqual(counts[v], expected[v]) }

        var hasher = SHA256()
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: bytes.count))
        let expectedHash = Array(hasher.finalize().prefix(16))
        let actualHash = Array(UnsafeRawBufferPointer(start: store.hash(level: 0, node: 0), count: 16))
        XCTAssertEqual(actualHash, expectedHash)
    }

    func testSaturatedBlockAllSameByte() throws {
        let bytes = [UInt8](repeating: 0x5A, count: BlockStore.blockSize)
        let url = try temporaryFile(named: "same.bin", bytes: bytes)
        let coordinator = ReadCoordinator()
        let (session, info) = try runSession(url: url, slot: 0, coordinator: coordinator)
        XCTAssertEqual(info.state, .complete)
        XCTAssertEqual(info.blockCount, 1)
        let counts = session.store.counts(level: 0, node: 0)
        XCTAssertEqual(counts[0x5A], 65535)
        var nonzero = 0
        for v in 0..<256 where counts[v] != 0 { nonzero += 1 }
        XCTAssertEqual(nonzero, 1)
    }

    func testMultiBlockRandomFileAndSuperblocks() throws {
        // 13 blocks -> partial final block, two superblock levels.
        var state: UInt64 = 0x9E3779B97F4A7C15
        func nextByte() -> UInt8 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return UInt8(truncatingIfNeeded: state >> 24)
        }
        let length = 13 * BlockStore.blockSize - 12345
        var bytes = [UInt8](repeating: 0, count: length)
        for i in 0..<length { bytes[i] = nextByte() }
        let url = try temporaryFile(named: "random.bin", bytes: bytes)
        let coordinator = ReadCoordinator()
        let (session, info) = try runSession(url: url, slot: 1, coordinator: coordinator)
        XCTAssertEqual(info.state, .complete)
        XCTAssertEqual(info.blockCount, 13)
        XCTAssertEqual(info.sha256Hex, hex(SHA256.hash(data: Data(bytes))))

        let store = session.store
        var expectedHashes: [[UInt8]] = []
        for block in 0..<13 {
            let start = block * BlockStore.blockSize
            let end = min(start + BlockStore.blockSize, length)
            let slice = bytes[start..<end]
            let counts = store.counts(level: 0, node: block)
            var expected = [UInt16](repeating: 0, count: 256)
            for b in slice { expected[Int(b)] += 1 }
            for v in 0..<256 { XCTAssertEqual(counts[v], expected[v], "block \(block) value \(v)") }

            var hasher = SHA256()
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: Array(slice), count: slice.count))
            let digest = Array(hasher.finalize())
            expectedHashes.append(Array(digest.prefix(16)))
            let actual = Array(UnsafeRawBufferPointer(start: store.hash(level: 0, node: block), count: 16))
            XCTAssertEqual(actual, expectedHashes[block])
        }

        // Level 1: nodes over blocks 0...7 and 8...12.
        var level1Hashes: [[UInt8]] = []
        for node in 0..<2 {
            let children = node == 0 ? Array(0..<8) : Array(8..<13)
            var hasher = SHA256()
            for child in children {
                let h = store.hash(level: 0, node: child).assumingMemoryBound(to: UInt8.self)
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: h, count: 16))
            }
            let expected = Array(hasher.finalize().prefix(16))
            let actual = Array(UnsafeRawBufferPointer(start: store.hash(level: 1, node: node), count: 16))
            XCTAssertEqual(actual, expected)
            level1Hashes.append(expected)

            let parentCounts = store.counts(level: 1, node: node)
            for v in 0..<256 {
                var sum = 0
                for child in children { sum += Int(store.counts(level: 0, node: child)[v]) }
                XCTAssertEqual(Int(parentCounts[v]), min(65535, sum / children.count))
            }
        }
        // Level 2: single node over both level-1 nodes.
        var rootHasher = SHA256()
        for h in level1Hashes { rootHasher.update(bufferPointer: UnsafeRawBufferPointer(start: h, count: 16)) }
        let expectedRoot = Array(rootHasher.finalize().prefix(16))
        let actualRoot = Array(UnsafeRawBufferPointer(start: store.hash(level: 2, node: 0), count: 16))
        XCTAssertEqual(actualRoot, expectedRoot)
    }

    func testTwoSessionsFinishConcurrently() throws {
        let size = 2 * 1024 * 1024 + 777
        var a = [UInt8](repeating: 0, count: size)
        var b = [UInt8](repeating: 0, count: size)
        for i in 0..<size {
            a[i] = UInt8((i * 31) & 0xff)
            b[i] = UInt8((i * 17 + 3) & 0xff)
        }
        let urlA = try temporaryFile(named: "a.bin", bytes: a)
        let urlB = try temporaryFile(named: "b.bin", bytes: b)
        let coordinator = ReadCoordinator()
        let sessionA = try FileSession(url: urlA, slot: 0, coordinator: coordinator)
        let sessionB = try FileSession(url: urlB, slot: 1, coordinator: coordinator)
        XCTAssertTrue(sessionA.waitUntilFinished(timeout: 30))
        XCTAssertTrue(sessionB.waitUntilFinished(timeout: 30))
        XCTAssertEqual(sessionA.snapshot().sha256Hex, hex(SHA256.hash(data: Data(a))))
        XCTAssertEqual(sessionB.snapshot().sha256Hex, hex(SHA256.hash(data: Data(b))))
        XCTAssertEqual(sessionA.blockProgress().completed, sessionA.blockCount)
        XCTAssertTrue(sessionA.blockProgress().allReady)
    }

    func testCancelStopsSession() throws {
        let size = 4 * 1024 * 1024
        let bytes = [UInt8](repeating: 1, count: size)
        let url = try temporaryFile(named: "cancel.bin", bytes: bytes)
        let coordinator = ReadCoordinator()
        let session = try FileSession(url: url, slot: 0, coordinator: coordinator)
        session.cancel()
        // Must not crash; may already have completed if it was fast.
        _ = session.waitUntilFinished(timeout: 5)
    }
}
