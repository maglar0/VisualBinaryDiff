import Foundation
import Darwin
import CryptoKit

/// Description of one aggregation level in a `BlockStore`.
///
/// Level 0 is the raw 64 KiB blocks of the file. Level `l` contains the
/// averages of groups of eight nodes of level `l - 1`. All offsets are byte
/// offsets into the corresponding backing allocation.
public struct BlockLevel: Equatable, Sendable {
    public let nodeCount: Int
    /// Number of level-0 blocks covered by one (full) node at this level: 8^l.
    public let span: Int
    public let countsOffset: Int
    public let hashesOffset: Int
}

/// Compact storage for the per-block information of one file.
///
/// Per 64 KiB block we keep:
///   * 256 `UInt16` byte-value counts (512 bytes), clamped at 65535
///   * a 128 bit truncated SHA-256 block hash (16 bytes)
///
/// Counts and hashes live in two separate allocations, both page aligned, so
/// the renderer can wrap them in `MTLBuffer`s without copying. The extra
/// superblock levels add roughly 1/7 of the level-0 size.
public final class BlockStore {
    public static let blockSize = 65536
    public static let blockSizeUInt64: UInt64 = 65536

    public let blockCount: Int
    public let levels: [BlockLevel]
    public let countsByteCount: Int
    public let hashesByteCount: Int
    /// Page-aligned allocation containing all count levels.
    public let countsPointer: UnsafeMutableRawPointer?
    /// Page-aligned allocation containing all hash levels.
    public let hashesPointer: UnsafeMutableRawPointer?

    /// Creates a zero-filled store able to hold `blockCount` blocks.
    /// Returns nil for a negative block count, integer overflow, or failed allocation.
    public init?(blockCount: Int) {
        guard blockCount >= 0 else { return nil }
        self.blockCount = blockCount

        var levels: [BlockLevel] = []
        var countsOffset = 0
        var hashesOffset = 0
        var nodeCount = blockCount
        var span = 1

        if nodeCount > 0 {
            while true {
                levels.append(BlockLevel(nodeCount: nodeCount,
                                         span: span,
                                         countsOffset: countsOffset,
                                         hashesOffset: hashesOffset))
                let (countsBytes, countsMulOverflow) = nodeCount.multipliedReportingOverflow(by: 512)
                let (hashesBytes, hashesMulOverflow) = nodeCount.multipliedReportingOverflow(by: 16)
                if countsMulOverflow || hashesMulOverflow { return nil }
                let (newCountsOffset, overflow1) = countsOffset.addingReportingOverflow(countsBytes)
                let (newHashesOffset, overflow2) = hashesOffset.addingReportingOverflow(hashesBytes)
                if overflow1 || overflow2 { return nil }
                countsOffset = newCountsOffset
                hashesOffset = newHashesOffset
                if nodeCount <= 1 { break }
                nodeCount = (nodeCount + 7) / 8
                let (newSpan, spanOverflow) = span.multipliedReportingOverflow(by: 8)
                if spanOverflow { return nil }
                span = newSpan
            }
        }

        let pageSize = Int(getpagesize())
        let alignment = max(4096, pageSize)
        let countsPtr = BlockStore.allocate(bytes: countsOffset, alignment: alignment)
        if countsOffset > 0 && countsPtr == nil { return nil }
        let hashesPtr = BlockStore.allocate(bytes: hashesOffset, alignment: alignment)
        if hashesOffset > 0 && hashesPtr == nil {
            if let p = countsPtr { free(p) }
            return nil
        }

        self.levels = levels
        self.countsByteCount = countsOffset
        self.hashesByteCount = hashesOffset
        self.countsPointer = countsPtr
        self.hashesPointer = hashesPtr
    }

    deinit {
        if let p = countsPointer { free(p) }
        if let p = hashesPointer { free(p) }
    }

    private static func allocate(bytes: Int, alignment: Int) -> UnsafeMutableRawPointer? {
        guard bytes > 0 else { return nil }
        var pointer: UnsafeMutableRawPointer?
        let result = posix_memalign(&pointer, alignment, bytes)
        guard result == 0, let p = pointer else { return nil }
        memset(p, 0, bytes)
        return p
    }

    /// Raw pointer to the first `UInt16` of the counts for `level`.
    public func countsBase(level: Int) -> UnsafeMutablePointer<UInt16> {
        precondition(level >= 0 && level < levels.count, "invalid block level")
        precondition(countsPointer != nil)
        return countsPointer!.advanced(by: levels[level].countsOffset)
            .assumingMemoryBound(to: UInt16.self)
    }

    /// Raw pointer to the counts of one node at `level`.
    public func counts(level: Int, node: Int) -> UnsafeMutablePointer<UInt16> {
        precondition(level >= 0 && level < levels.count, "invalid block level")
        precondition(node >= 0 && node < levels[level].nodeCount, "invalid node")
        return countsBase(level: level).advanced(by: node * 256)
    }

    /// Raw pointer to the first hash byte for `level`.
    public func hashesBase(level: Int) -> UnsafeMutableRawPointer {
        precondition(level >= 0 && level < levels.count, "invalid block level")
        precondition(hashesPointer != nil)
        return hashesPointer!.advanced(by: levels[level].hashesOffset)
    }

    /// Raw pointer to the 16 hash bytes of one node at `level`.
    public func hash(level: Int, node: Int) -> UnsafeMutableRawPointer {
        precondition(level >= 0 && level < levels.count, "invalid block level")
        precondition(node >= 0 && node < levels[level].nodeCount, "invalid node")
        return hashesBase(level: level).advanced(by: node * 16)
    }

    /// Builds one superblock node from its already computed children.
    ///
    /// Counts are the average of the (up to eight) children. A child whose
    /// counts are a single 65535 and zero everywhere else has lost one count to
    /// the 16-bit clamp, so it is interpreted as 65536 while averaging. The
    /// resulting averages are clamped to 65535 as well.
    /// The hash is SHA-256 over the concatenated child hashes, truncated to 128 bits.
    @discardableResult
    public func buildNode(level: Int, node: Int) -> Bool {
        precondition(level >= 1 && level < levels.count, "superblock level required")
        let levelInfo = levels[level]
        let childInfo = levels[level - 1]
        guard node >= 0 && node < levelInfo.nodeCount else { return false }
        let childStart = node * 8
        let childEnd = min(childStart + 8, childInfo.nodeCount)
        let children = childEnd - childStart
        guard children > 0 else { return false }

        let childCounts = countsBase(level: level - 1).advanced(by: childStart * 256)
        let parentCounts = countsBase(level: level).advanced(by: node * 256)

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8) { flags in
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8) { values in
                // Detect the clamped 65536 -> 65535 case for each child.
                for c in 0..<children {
                    let p = childCounts + c * 256
                    var nonzero = 0
                    var saturated = false
                    var saturatedValue: UInt8 = 0
                    for v in 0..<256 {
                        let value = p[v]
                        if value != 0 {
                            nonzero += 1
                            if value == 65535 {
                                saturated = true
                                saturatedValue = UInt8(v)
                            }
                        }
                    }
                    if nonzero == 1 && saturated {
                        flags[c] = 1
                        values[c] = saturatedValue
                    } else {
                        flags[c] = 0
                        values[c] = 0
                    }
                }

                let divisor = UInt64(children)
                for v in 0..<256 {
                    var sum: UInt64 = 0
                    let v8 = UInt8(v)
                    for c in 0..<children {
                        if flags[c] != 0 && values[c] == v8 {
                            sum += 65536
                        } else {
                            sum += UInt64(childCounts[c * 256 + v])
                        }
                    }
                    let average = sum / divisor
                    parentCounts[v] = average > 65535 ? 65535 : UInt16(average)
                }
            }
        }

        let childHashes = UnsafeRawPointer(hashesBase(level: level - 1))
            .assumingMemoryBound(to: UInt8.self)
            .advanced(by: childStart * 16)
        var hasher = SHA256()
        for c in 0..<children {
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: childHashes + c * 16, count: 16))
        }
        let digest = hasher.finalize()
        let destination = hash(level: level, node: node).assumingMemoryBound(to: UInt8.self)
        var index = 0
        for byte in digest {
            if index >= 16 { break }
            destination[index] = byte
            index += 1
        }
        return true
    }
}
