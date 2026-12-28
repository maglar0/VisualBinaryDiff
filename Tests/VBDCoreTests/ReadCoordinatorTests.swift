import XCTest
@testable import VBDCore

final class ReadCoordinatorTests: XCTestCase {
    func testSameExternalVolumeAlternatesChunks() {
        let coordinator = ReadCoordinator()
        let tokenA = UUID()
        let tokenB = UUID()
        coordinator.register(slot: 0, token: tokenA, driveID: "disk7", isExternal: true)
        coordinator.register(slot: 1, token: tokenB, driveID: "disk7", isExternal: true)
        XCTAssertTrue(coordinator.isAlternating)

        let lock = NSLock()
        var events: [Int] = []
        let group = DispatchGroup()
        for (slot, token) in [(0, tokenA), (1, tokenB)] {
            DispatchQueue.global().async(group: group) {
                for _ in 0..<3 {
                    guard coordinator.beginChunk(slot: slot, token: token) else { return }
                    lock.lock()
                    events.append(slot)
                    lock.unlock()
                    usleep(1000)
                    coordinator.endChunk(slot: slot, token: token)
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(events, [0, 1, 0, 1, 0, 1])
    }

    func testDifferentOrInternalVolumesRunInParallel() {
        let coordinator = ReadCoordinator()
        let tokenA = UUID()
        let tokenB = UUID()
        coordinator.register(slot: 0, token: tokenA, driveID: "disk1", isExternal: true)
        coordinator.register(slot: 1, token: tokenB, driveID: "disk2", isExternal: true)
        XCTAssertFalse(coordinator.isAlternating)

        let tokenC = UUID()
        let tokenD = UUID()
        let internalCoordinator = ReadCoordinator()
        internalCoordinator.register(slot: 0, token: tokenC, driveID: "disk3", isExternal: false)
        internalCoordinator.register(slot: 1, token: tokenD, driveID: "disk3", isExternal: false)
        XCTAssertFalse(internalCoordinator.isAlternating)
    }

    func testUnregisterWakesWaitingSlot() {
        let coordinator = ReadCoordinator()
        let tokenA = UUID()
        let tokenB = UUID()
        coordinator.register(slot: 0, token: tokenA, driveID: "disk9", isExternal: true)
        coordinator.register(slot: 1, token: tokenB, driveID: "disk9", isExternal: true)
        // Slot 1 waits for slot 0's turn.
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            started.signal()
            let allowed = coordinator.beginChunk(slot: 1, token: tokenB)
            XCTAssertTrue(allowed)
            coordinator.endChunk(slot: 1, token: tokenB)
            finished.signal()
        }
        started.wait()
        usleep(20_000)
        coordinator.unregister(slot: 0, token: tokenA)
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
    }
}

final class VolumeInspectorTests: XCTestCase {
    func testWholeDiskNameParsing() {
        XCTAssertEqual(VolumeInspector.wholeDiskName("disk11"), "disk11")
        XCTAssertEqual(VolumeInspector.wholeDiskName("disk3s5"), "disk3")
        XCTAssertEqual(VolumeInspector.wholeDiskName("rdisk2s1"), "disk2")
        XCTAssertEqual(VolumeInspector.wholeDiskName("disk3s1s1"), "disk3")
    }
}
