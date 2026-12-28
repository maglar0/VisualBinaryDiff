import Foundation
import Darwin

/// Relationship between two fully-read files.
public enum FileRelation: Equatable, Sendable {
    /// Same size and every byte matches.
    case identical
    /// Same size or different size, but not a full match / prefix match.
    case different
    /// The smaller file matches the beginning of the larger file for every
    /// byte it contains. `extraBytes` is how many bytes the larger file has
    /// beyond the end of the smaller one.
    case prefixMatch(extraBytes: Int64)
}

public enum FileComparer {
    /// Returns nil if the block hashes are not ready yet or the files could not
    /// be inspected. Both sessions must have finished reading their blocks.
    ///
    /// Full blocks are compared via their 128-bit hashes. If the smaller file
    /// ends in a partial block, its hash covers fewer bytes than the larger
    /// file's corresponding block, so that block must be compared byte-for-byte
    /// by re-reading the relevant range from both files.
    public static func relation(left: FileSession, right: FileSession) -> FileRelation? {
        let lp = left.blockProgress()
        let rp = right.blockProgress()
        guard lp.allReady, rp.allReady else { return nil }

        if left.size == right.size {
            if left.size == 0 { return .identical }
            guard let lh = left.store.hashesPointer, let rh = right.store.hashesPointer else {
                return nil
            }
            for i in 0..<left.blockCount {
                if memcmp(lh.advanced(by: i * 16), rh.advanced(by: i * 16), 16) != 0 {
                    return .different
                }
            }
            return .identical
        }

        let small = left.size < right.size ? left : right
        let large = left.size < right.size ? right : left
        let fullBlocks = Int(small.size / Int64(BlockStore.blockSize))

        if fullBlocks > 0 {
            guard let sh = small.store.hashesPointer, let lh = large.store.hashesPointer else {
                return nil
            }
            let sPtr = UnsafeRawPointer(sh)
            let lPtr = UnsafeRawPointer(lh)
            for i in 0..<fullBlocks {
                if memcmp(sPtr.advanced(by: i * 16), lPtr.advanced(by: i * 16), 16) != 0 {
                    return .different
                }
            }
        }

        let remainder = Int(small.size % Int64(BlockStore.blockSize))
        if remainder > 0 {
            let offset = Int64(fullBlocks) * Int64(BlockStore.blockSize)
            guard let equal = compareRanges(small, large, offset: offset, length: remainder) else {
                return nil
            }
            if !equal { return .different }
        }

        return .prefixMatch(extraBytes: large.size - small.size)
    }

    /// Compares `length` bytes at `offset` in both files. Prefers the existing
    /// lazy mmap; falls back to `pread` if mapping is unavailable.
    private static func compareRanges(_ a: FileSession, _ b: FileSession,
                                      offset: Int64, length: Int) -> Bool? {
        guard length > 0 else { return true }
        if let ap = a.mappedBytes()?.pointer, let bp = b.mappedBytes()?.pointer {
            let off = Int(offset)
            return memcmp(ap.advanced(by: off), bp.advanced(by: off), length) == 0
        }

        let fda = open(a.path, O_RDONLY)
        guard fda >= 0 else { return nil }
        defer { close(fda) }
        let fdb = open(b.path, O_RDONLY)
        guard fdb >= 0 else { return nil }
        defer { close(fdb) }

        var bufA = [UInt8](repeating: 0, count: length)
        var bufB = [UInt8](repeating: 0, count: length)

        func readFull(_ fd: Int32, _ buffer: inout [UInt8]) -> Bool {
            var done = 0
            while done < length {
                let n = buffer.withUnsafeMutableBytes { raw -> Int in
                    pread(fd, raw.baseAddress!.advanced(by: done), length - done, off_t(offset) + off_t(done))
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                done += n
            }
            return true
        }

        guard readFull(fda, &bufA), readFull(fdb, &bufB) else { return nil }
        return bufA.withUnsafeBytes { pa in
            bufB.withUnsafeBytes { pb in
                memcmp(pa.baseAddress!, pb.baseAddress!, length) == 0
            }
        }
    }
}
