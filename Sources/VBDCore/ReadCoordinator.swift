import Foundation

/// Coordinates disk reads for the two open files.
///
/// * Different volumes: both readers run freely in parallel.
/// * Same internal volume: both readers run freely in parallel.
/// * Same external volume: readers take turns, each reading one 64 MiB chunk
///   at a time. This keeps an external mechanical drive on a single sequential
///   stream instead of seeking between two files.
public final class ReadCoordinator {
    public static let alternatingChunkSize: Int64 = 64 * 1024 * 1024

    private struct Active {
        let token: UUID
        let driveID: String
        let isExternal: Bool
    }

    private let condition = NSCondition()
    private var active: [Active?] = [nil, nil]
    private var alternating = false
    /// Slot whose turn it is while `alternating` is true.
    private var turn = 0
    /// True when the slot already owns the current turn (possibly because it
    /// was mid-chunk when alternation got activated).
    private var holding: [Bool] = [false, false]

    public init() {}

    public func register(slot: Int, token: UUID, driveID: String, isExternal: Bool) {
        guard slot == 0 || slot == 1 else { return }
        condition.lock()
        active[slot] = Active(token: token, driveID: driveID, isExternal: isExternal)
        if let other = active[1 - slot],
           other.driveID == driveID,
           isExternal,
           other.isExternal {
            alternating = true
            // The existing slot 0 continues any in-flight chunk; slot 0 always
            // goes first. If slot 0 is the newcomer it simply starts its first
            // chunk immediately.
            turn = 0
            holding = [true, false]
        } else {
            alternating = false
            holding = [false, false]
        }
        condition.broadcast()
        condition.unlock()
    }

    public func unregister(slot: Int, token: UUID) {
        guard slot == 0 || slot == 1 else { return }
        condition.lock()
        if active[slot]?.token == token {
            active[slot] = nil
            if alternating {
                alternating = false
                holding = [false, false]
            }
            condition.broadcast()
        }
        condition.unlock()
    }

    /// Blocks until `slot` may read its next chunk. Returns false if the
    /// registration is no longer active (cancelled or replaced).
    public func beginChunk(slot: Int, token: UUID) -> Bool {
        guard slot == 0 || slot == 1 else { return false }
        condition.lock()
        defer { condition.unlock() }
        while let current = active[slot],
              current.token == token,
              alternating,
              turn != slot {
            condition.wait()
        }
        guard let current = active[slot], current.token == token else {
            return false
        }
        if alternating && turn == slot {
            holding[slot] = true
        }
        return true
    }

    /// Called after one 64 MiB chunk has been issued to the disk (or at EOF).
    public func endChunk(slot: Int, token: UUID) {
        guard slot == 0 || slot == 1 else { return }
        condition.lock()
        if active[slot]?.token == token {
            if alternating && holding[slot] {
                holding[slot] = false
                if turn == slot {
                    turn = 1 - slot
                }
                condition.broadcast()
            } else {
                holding[slot] = false
            }
        }
        condition.unlock()
    }

    /// Exposed for tests and diagnostics.
    public var isAlternating: Bool {
        condition.lock()
        defer { condition.unlock() }
        return alternating
    }
}
