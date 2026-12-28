import XCTest
import CryptoKit
@testable import VBDCore

final class BlockStoreTests: XCTestCase {
    func testLevelLayoutAndOffsets() {
        let store = BlockStore(blockCount: 10)!
        XCTAssertEqual(store.levels.map(\.nodeCount), [10, 2, 1])
        XCTAssertEqual(store.levels.map(\.span), [1, 8, 64])
        XCTAssertEqual(store.levels.map(\.countsOffset), [0, 10 * 512, 10 * 512 + 2 * 512])
        XCTAssertEqual(store.levels.map(\.hashesOffset), [0, 10 * 16, (10 + 2) * 16])
        XCTAssertEqual(store.countsByteCount, (10 + 2 + 1) * 512)
        XCTAssertEqual(store.hashesByteCount, (10 + 2 + 1) * 16)
        // Roughly 528 bytes per level-0 block plus ~1/7 for superblocks.
        let perBlock = Double(store.countsByteCount + store.hashesByteCount) / 10.0
        XCTAssertLessThan(perBlock, 700.0)
        XCTAssertGreaterThan(perBlock, 600.0)
    }

    func testEmptyStoreHasNoLevels() {
        let store = BlockStore(blockCount: 0)!
        XCTAssertTrue(store.levels.isEmpty)
        XCTAssertEqual(store.countsByteCount, 0)
        XCTAssertEqual(store.hashesByteCount, 0)
    }

    func testSuperblockAveragingRecreatesSaturated65536AndHashesChildren() {
        let store = BlockStore(blockCount: 8)!
        for block in 0..<8 {
            let counts = store.counts(level: 0, node: block)
            let value = block < 4 ? 0x41 : 0x42
            counts[value] = 65535
            let hash = store.hash(level: 0, node: block).assumingMemoryBound(to: UInt8.self)
            for i in 0..<16 { hash[i] = UInt8((block * 31 + i) & 0xff) }
        }
        XCTAssertTrue(store.buildNode(level: 1, node: 0))
        let parent = store.counts(level: 1, node: 0)
        XCTAssertEqual(parent[0x41], 32768)
        XCTAssertEqual(parent[0x42], 32768)
        XCTAssertEqual(parent[0x43], 0)

        var hasher = SHA256()
        for block in 0..<8 {
            let h = store.hash(level: 0, node: block).assumingMemoryBound(to: UInt8.self)
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: h, count: 16))
        }
        let expected = Array(hasher.finalize().prefix(16))
        let actual = Array(UnsafeRawBufferPointer(start: store.hash(level: 1, node: 0), count: 16))
        XCTAssertEqual(actual, expected)
    }

    func testPartialGroupAndMultipleLevels() {
        let store = BlockStore(blockCount: 10)!
        // Two distinct byte values per block, total always 1000 in this synthetic data.
        for block in 0..<10 {
            let c = store.counts(level: 0, node: block)
            c[1] = UInt16(100 + block)
            c[2] = UInt16(900 - block)
            let h = store.hash(level: 0, node: block).assumingMemoryBound(to: UInt8.self)
            for i in 0..<16 { h[i] = UInt8((block + i) & 0xff) }
        }
        // node 0 of level 1 covers blocks 0...7
        XCTAssertTrue(store.buildNode(level: 1, node: 0))
        let p0 = store.counts(level: 1, node: 0)
        XCTAssertEqual(p0[1], 103) // (100+...+107)/8 = 103
        XCTAssertEqual(p0[2], 896)  // (900+...+893)/8 = 896
        // node 1 covers blocks 8,9
        XCTAssertTrue(store.buildNode(level: 1, node: 1))
        let p1 = store.counts(level: 1, node: 1)
        XCTAssertEqual(p1[1], 108) // (108+109)/2
        XCTAssertEqual(p1[2], 891) // (892+891)/2
        // level 2 averages the two level-1 nodes
        XCTAssertTrue(store.buildNode(level: 2, node: 0))
        let root = store.counts(level: 2, node: 0)
        XCTAssertEqual(root[1], (103 + 108) / 2)
        XCTAssertEqual(root[2], (896 + 891) / 2)
    }
}
