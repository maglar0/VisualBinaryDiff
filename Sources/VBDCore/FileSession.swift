import Foundation
import Darwin
import CryptoKit

public enum ReadState: Equatable, Sendable {
    case reading
    case complete
    case failed(String)
}

public enum FileSessionError: LocalizedError, Sendable {
    case invalidSlot
    case cannotOpen(path: String, reason: String)
    case notRegularFile(path: String)
    case outOfMemory(path: String)
    case tooLarge(path: String)

    public var errorDescription: String? {
        switch self {
        case .invalidSlot:
            return "Internal error: invalid file slot."
        case let .cannotOpen(path, reason):
            return "Could not open \(path): \(reason)"
        case let .notRegularFile(path):
            return "Not a regular file: \(path)"
        case let .outOfMemory(path):
            return "Not enough memory to build the block map for \(path)."
        case let .tooLarge(path):
            return "File is too large to index: \(path)"
        }
    }
}

/// Immutable-ish summary of a session for the UI.
public struct SessionInfo: Sendable {
    public let id: UUID
    public let url: URL
    public let name: String
    public let path: String
    public let size: Int64
    public let blockCount: Int
    public let state: ReadState
    public let displayCompleted: Int
    public let bytesRead: Int64
    public let sha256Hex: String?
    public let speedBytesPerSecond: Double
    public let errorMessage: String?
}

/// One opened file: owns its compact block store and drives the read/compute pipeline.
///
/// The reader thread reads 64 KiB blocks into pooled buffers and hands each
/// buffer to three independent workers:
///   * the full-file SHA-256 thread (serial, highest QoS, in file order)
///   * the per-block truncated SHA-256 thread
///   * the byte-value counting thread
///
/// A block only becomes visible to the renderer once both the block hash and
/// the counts are ready, and blocks become visible strictly in file order so
/// superblocks can be aggregated incrementally while reading.
public final class FileSession: @unchecked Sendable {
    public let id: UUID
    public let token: UUID
    public let url: URL
    public let name: String
    public let path: String
    public let size: Int64
    public let blockCount: Int
    public let slot: Int
    public let driveID: String
    public let isExternal: Bool
    public let store: BlockStore

    private let coordinator: ReadCoordinator
    private let stateLock = NSLock()
    private var state: ReadState = .reading
    private var readyCounts: [UInt8]
    private var builtCounts: [Int]
    private var nextDisplay = 0
    private var completedDisplay = 0
    private var hashComplete = false
    private var fullHash: [UInt8]?
    private var cancelled = false
    private var bytesRead: Int64 = 0
    private var rateSamples: [(time: Double, rate: Double)] = []
    private var lastSampleTime: Double
    private var lastSampleBytes: Int64 = 0
    private let startTime: Double

    private let pool: BufferPool
    private let fullHashQueue: DispatchQueue
    private let blockHashQueue: DispatchQueue
    private let countQueue: DispatchQueue
    private let fullHashState = FullHashState()

    public init(url: URL, slot: Int, coordinator: ReadCoordinator) throws {
        guard slot == 0 || slot == 1 else { throw FileSessionError.invalidSlot }
        let path = url.path
        var st = stat()
        guard stat(path, &st) == 0 else {
            let code = errno
            throw FileSessionError.cannotOpen(path: path, reason: String(cString: strerror(code)))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw FileSessionError.notRegularFile(path: path)
        }
        let size = Int64(st.st_size)
        guard size >= 0 else { throw FileSessionError.tooLarge(path: path) }
        let (sum, overflow) = size.addingReportingOverflow(65535)
        guard !overflow else { throw FileSessionError.tooLarge(path: path) }
        let blocks64 = sum / 65536
        guard let blockCount = Int(exactly: blocks64) else {
            throw FileSessionError.tooLarge(path: path)
        }
        guard let store = BlockStore(blockCount: blockCount) else {
            throw FileSessionError.outOfMemory(path: path)
        }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else {
            let code = errno
            throw FileSessionError.cannotOpen(path: path, reason: String(cString: strerror(code)))
        }
        let volumeInfo = VolumeInspector.info(for: url)
        let sessionID = UUID()

        self.id = sessionID
        self.token = UUID()
        self.url = url
        self.name = url.lastPathComponent
        self.path = path
        self.size = size
        self.blockCount = blockCount
        self.slot = slot
        self.driveID = volumeInfo.driveID
        self.isExternal = volumeInfo.isExternal
        self.store = store
        self.coordinator = coordinator
        self.readyCounts = [UInt8](repeating: 0, count: blockCount)
        self.builtCounts = [Int](repeating: 0, count: store.levels.count)
        self.pool = BufferPool(capacity: 512, blockSize: BlockStore.blockSize)
        self.fullHashQueue = DispatchQueue(label: "vbd.fullhash.\(sessionID.uuidString)", qos: .userInteractive)
        self.blockHashQueue = DispatchQueue(label: "vbd.blockhash.\(sessionID.uuidString)", qos: .userInitiated)
        self.countQueue = DispatchQueue(label: "vbd.count.\(sessionID.uuidString)", qos: .userInitiated)
        let now = ProcessInfo.processInfo.systemUptime
        self.startTime = now
        self.lastSampleTime = now

        coordinator.register(slot: slot,
                             token: self.token,
                             driveID: self.driveID,
                             isExternal: self.isExternal)

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            self.readLoop(fd: fd)
        }
    }

    deinit {
        // The reader always closes its descriptor in `readLoop`'s defer.
    }

    // MARK: - Public snapshots

    public func snapshot() -> SessionInfo {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        let currentState = state
        let completed = completedDisplay
        let read = bytesRead
        let hash = fullHash?.map { String(format: "%02x", $0) }.joined()
        var speed = 0.0
        if case .reading = currentState {
            // Record an observation at every snapshot too. This inserts
            // zero-rate samples while the reader is waiting (for example for
            // its turn on an external drive), so the displayed speed is the
            // true average over the last 10 seconds instead of only the
            // active bursts.
            appendRateSampleLocked(now: now)
            var sum = 0.0
            var count = 0
            for sample in rateSamples where now - sample.time <= 10.0 {
                sum += sample.rate
                count += 1
            }
            if count > 0 {
                speed = sum / Double(count)
            } else {
                let elapsed = now - startTime
                if elapsed > 0 { speed = Double(read) / elapsed }
            }
        }
        stateLock.unlock()
        var message: String?
        if case let .failed(text) = currentState { message = text }
        return SessionInfo(id: id,
                           url: url,
                           name: name,
                           path: path,
                           size: size,
                           blockCount: blockCount,
                           state: currentState,
                           displayCompleted: completed,
                           bytesRead: read,
                           sha256Hex: hash,
                           speedBytesPerSecond: speed,
                           errorMessage: message)
    }

    /// Progress in terms of renderable blocks: `completed` blocks are
    /// guaranteed to have both counts and a block hash. `allReady` says the
    /// block hashes for the whole file are present (the full-file SHA-256 may
    /// still be finalizing).
    public func blockProgress() -> (completed: Int, allReady: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        let completed = completedDisplay
        var failed = false
        if case .failed = state { failed = true }
        return (completed, !failed && completed == blockCount)
    }

    public func stateValue() -> ReadState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return state
    }

    public func waitUntilFinished(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if case .reading = stateValue() {
                usleep(2000)
                continue
            }
            return true
        }
        return false
    }

    /// Stops reading and wakes a reader blocked on the external-drive turn.
    public func cancel() {
        stateLock.lock()
        cancelled = true
        if case .reading = state {
            state = .failed("Cancelled")
        }
        stateLock.unlock()
        coordinator.unregister(slot: slot, token: token)
    }

    public var isCancelled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelled
    }

    // MARK: - Memory-mapped view for detailed (byte-level) rendering

    private var mappedPointer: UnsafeRawPointer?
    private var mappedLength: Int = 0
    private var mmapAttempted = false
    private let mmapLock = NSLock()

    /// Lazily memory-maps the file for detail rendering. Safe to call from a
    /// background thread; the mapping lives until the session is deallocated.
    public func mappedBytes() -> (pointer: UnsafeRawPointer, length: Int)? {
        mmapLock.lock()
        defer { mmapLock.unlock() }
        if mmapAttempted {
            if let p = mappedPointer, mappedLength > 0 { return (p, mappedLength) }
            return nil
        }
        mmapAttempted = true
        guard size > 0, let length = Int(exactly: size) else { return nil }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        let p = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0)
        close(fd)
        guard let pointer = p, pointer != MAP_FAILED else { return nil }
        mappedPointer = UnsafeRawPointer(pointer)
        mappedLength = length
        return (UnsafeRawPointer(pointer), length)
    }

    // MARK: - Submission to workers

    private func readLoop(fd: Int32) {
        var didBegin = false
        var chunkRemaining = ReadCoordinator.alternatingChunkSize
        var blockIndex = 0
        var totalRead: Int64 = 0
        let fullState = fullHashState
        let blockSize = BlockStore.blockSize

        defer {
            if didBegin { coordinator.endChunk(slot: slot, token: token) }
            close(fd)
            coordinator.unregister(slot: slot, token: token)
        }

        while true {
            if isCancelled { return }
            if totalRead >= size { break }
            if chunkRemaining <= 0 {
                if didBegin {
                    coordinator.endChunk(slot: slot, token: token)
                    didBegin = false
                }
                chunkRemaining = ReadCoordinator.alternatingChunkSize
            }
            if !didBegin {
                if !coordinator.beginChunk(slot: slot, token: token) { return }
                didBegin = true
                chunkRemaining = ReadCoordinator.alternatingChunkSize
            }

            guard let pointer = pool.acquire() else {
                fail("Out of memory while reading.")
                return
            }
            var got = 0
            var readErrno: Int32 = 0
            while got < blockSize {
                let n = read(fd, pointer.advanced(by: got), blockSize - got)
                if n < 0 {
                    if errno == EINTR { continue }
                    readErrno = errno
                    break
                }
                if n == 0 { break }
                got += n
            }
            if readErrno != 0 {
                pool.release(pointer)
                fail("Read failed: \(String(cString: strerror(readErrno)))")
                return
            }
            if got == 0 {
                pool.release(pointer)
                break
            }
            if isCancelled {
                pool.release(pointer)
                return
            }
            if blockIndex >= blockCount {
                pool.release(pointer)
                fail("The file grew while it was being read.")
                return
            }

            let index = blockIndex
            let blockLength = got
            let buffer = BlockBuffer(pointer: pointer, length: blockLength, index: index, pool: pool)
            recordProgress(Int64(blockLength))
            totalRead += Int64(blockLength)

            // Full-file SHA-256 (serial, ordered, high priority).
            fullHashQueue.async { [self] in
                if !self.isCancelled {
                    let raw = UnsafeRawBufferPointer(start: pointer, count: blockLength)
                    fullState.hasher.update(bufferPointer: raw)
                }
                buffer.release()
            }

            // Per-block truncated SHA-256.
            blockHashQueue.async { [self] in
                if !self.isCancelled {
                    let raw = UnsafeRawBufferPointer(start: pointer, count: blockLength)
                    var hasher = SHA256()
                    hasher.update(bufferPointer: raw)
                    let digest = hasher.finalize()
                    let destination = self.store.hash(level: 0, node: index)
                        .assumingMemoryBound(to: UInt8.self)
                    var j = 0
                    for byte in digest {
                        if j >= 16 { break }
                        destination[j] = byte
                        j += 1
                    }
                }
                self.blockTaskFinished(index)
                buffer.release()
            }

            // Byte-value counting.
            countQueue.async { [self] in
                if !self.isCancelled {
                    self.computeCounts(pointer: pointer, length: blockLength, index: index)
                }
                self.blockTaskFinished(index)
                buffer.release()
            }

            blockIndex += 1
            chunkRemaining -= Int64(blockLength)
        }

        if isCancelled { return }
        if totalRead != size || blockIndex != blockCount {
            fail("The file changed while it was being read.")
            return
        }
        // Serial queue FIFO guarantees every block has been hashed first.
        fullHashQueue.async { [self] in
            let digest = fullState.hasher.finalize()
            self.finalizeHash(digest)
        }
    }

    private func computeCounts(pointer: UnsafeMutableRawPointer, length: Int, index: Int) {
        let destination = store.counts(level: 0, node: index)
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 256) { counts in
            counts.initialize(repeating: 0)
            let base = counts.baseAddress!
            let bytes = pointer.assumingMemoryBound(to: UInt8.self)
            for i in 0..<length {
                base[Int(bytes[i])] += 1
            }
            for v in 0..<256 {
                let c = base[v]
                destination[v] = c > 65535 ? 65535 : UInt16(c)
            }
        }
    }

    private func recordProgress(_ delta: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        bytesRead += delta
        appendRateSampleLocked(now: now)
        stateLock.unlock()
    }

    /// Caller holds `stateLock`. Stores the average rate since the previous
    /// observation (which can legitimately be zero while waiting for an I/O
    /// turn or while the full-file hash is finalizing) and keeps the samples
    /// from the last 10 seconds.
    private func appendRateSampleLocked(now: Double) {
        let elapsed = now - lastSampleTime
        guard elapsed >= 0.05 else { return }
        let delta = bytesRead - lastSampleBytes
        let rate = elapsed > 0 ? Double(delta) / elapsed : 0
        rateSamples.append((now, rate))
        if rateSamples.count > 16 {
            rateSamples.removeAll { now - $0.time > 10.0 }
        } else if rateSamples.count > 400 {
            rateSamples.removeFirst(rateSamples.count - 400)
        }
        lastSampleTime = now
        lastSampleBytes = bytesRead
    }

    private func blockTaskFinished(_ index: Int) {
        stateLock.lock()
        readyCounts[index] &+= 1
        if readyCounts[index] == 2 {
            while nextDisplay < blockCount && readyCounts[nextDisplay] == 2 {
                nextDisplay += 1
                buildSuperblocksLocked(upTo: nextDisplay)
            }
            completedDisplay = nextDisplay
            checkCompletionLocked()
        }
        stateLock.unlock()
    }

    /// Caller holds `stateLock`.
    private func buildSuperblocksLocked(upTo readyBlocks: Int) {
        guard !builtCounts.isEmpty else { return }
        builtCounts[0] = readyBlocks
        guard builtCounts.count > 1 else { return }
        for level in 1..<builtCounts.count {
            let levelInfo = store.levels[level]
            let childNodeCount = store.levels[level - 1].nodeCount
            while builtCounts[level] < levelInfo.nodeCount {
                let node = builtCounts[level]
                let childStart = node * 8
                let childEnd = min(childStart + 8, childNodeCount)
                if childEnd <= builtCounts[level - 1] {
                    store.buildNode(level: level, node: node)
                    builtCounts[level] += 1
                } else {
                    break
                }
            }
        }
    }

    /// Caller holds `stateLock`.
    private func checkCompletionLocked() {
        guard hashComplete, completedDisplay == blockCount else { return }
        if case .reading = state {
            state = .complete
        }
    }

    private func finalizeHash(_ digest: SHA256.Digest) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32)
        for byte in digest { bytes.append(byte) }
        stateLock.lock()
        if cancelled {
            stateLock.unlock()
            return
        }
        fullHash = bytes
        hashComplete = true
        checkCompletionLocked()
        stateLock.unlock()
    }

    private func fail(_ message: String) {
        stateLock.lock()
        if case .reading = state {
            state = .failed(message)
        }
        stateLock.unlock()
    }
}

// MARK: - Private helpers

private final class FullHashState {
    var hasher = SHA256()
}

private final class BufferPool: @unchecked Sendable {
    private let semaphore: DispatchSemaphore
    private let lock = NSLock()
    private var freePointers: [UnsafeMutableRawPointer] = []
    private let blockSize: Int

    init(capacity: Int, blockSize: Int) {
        self.blockSize = blockSize
        let alignment = max(64, Int(getpagesize()))
        var allocated: [UnsafeMutableRawPointer] = []
        allocated.reserveCapacity(capacity)
        for _ in 0..<capacity {
            var pointer: UnsafeMutableRawPointer?
            if posix_memalign(&pointer, alignment, blockSize) == 0, let p = pointer {
                allocated.append(p)
            }
        }
        self.freePointers = allocated
        self.semaphore = DispatchSemaphore(value: allocated.count)
    }

    deinit {
        for p in freePointers { free(p) }
    }

    func acquire() -> UnsafeMutableRawPointer? {
        semaphore.wait()
        lock.lock()
        let p = freePointers.popLast()
        lock.unlock()
        if p == nil { semaphore.signal() }
        return p
    }

    func release(_ pointer: UnsafeMutableRawPointer) {
        lock.lock()
        freePointers.append(pointer)
        lock.unlock()
        semaphore.signal()
    }
}

private final class BlockBuffer: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    let length: Int
    let index: Int
    private let pool: BufferPool
    private let lock = NSLock()
    private var pending = 3

    init(pointer: UnsafeMutableRawPointer, length: Int, index: Int, pool: BufferPool) {
        self.pointer = pointer
        self.length = length
        self.index = index
        self.pool = pool
    }

    func release() {
        lock.lock()
        pending -= 1
        let finished = pending == 0
        lock.unlock()
        if finished {
            pool.release(pointer)
        }
    }
}
