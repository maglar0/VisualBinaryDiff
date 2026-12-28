import XCTest
@testable import VBDCore

final class RenderCoordinatorTests: XCTestCase {
    private func makeSession(size: Int, slot: Int, coordinator: ReadCoordinator) throws -> FileSession {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vbd-coord-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("f\(slot).bin")
        try Data([UInt8](repeating: UInt8(slot + 1), count: size)).write(to: url)
        return try FileSession(url: url, slot: slot, coordinator: coordinator)
    }

    func testZoomClampingAnchoringAndPanning() throws {
        let coordinator = RenderCoordinator()
        let reader = ReadCoordinator()
        let left = try makeSession(size: 10_000, slot: 0, coordinator: reader)
        let right = try makeSession(size: 20_000, slot: 1, coordinator: reader)
        coordinator.setSession(left, side: .left)
        coordinator.setSession(right, side: .right)
        coordinator.updateCanvas(width: 1000, height: 1000)
        XCTAssertEqual(coordinator.maxSize, 20_000)
        XCTAssertEqual(coordinator.zoom, 1)
        XCTAssertEqual(coordinator.scrollByte, 0)
        XCTAssertEqual(coordinator.maxZoom(), 20, accuracy: 0.0001)

        // Zoom in around the middle: the world byte under the anchor stays put.
        coordinator.zoom(by: 2, anchorFraction: 0.5)
        XCTAssertEqual(coordinator.zoom, 2, accuracy: 0.0001)
        XCTAssertEqual(coordinator.scrollByte, 5000, accuracy: 0.0001)

        // Panning is clamped to the visible range.
        coordinator.pan(byByteDelta: 100_000)
        XCTAssertEqual(coordinator.scrollByte, 10_000, accuracy: 0.0001)
        coordinator.pan(byByteDelta: -100_000)
        XCTAssertEqual(coordinator.scrollByte, 0, accuracy: 0.0001)

        // Cannot zoom out past the file filling the canvas.
        coordinator.zoom(by: 0.01, anchorFraction: 0.5)
        XCTAssertEqual(coordinator.zoom, 1, accuracy: 0.0001)
        XCTAssertEqual(coordinator.scrollByte, 0, accuracy: 0.0001)

        // Cannot zoom in past one pixel per byte.
        coordinator.zoom(by: 1_000_000, anchorFraction: 0.5)
        XCTAssertEqual(coordinator.zoom, 20, accuracy: 0.0001)

        // Resizing the canvas lowers the maximum zoom and clamps scroll again.
        coordinator.updateCanvas(width: 1000, height: 2000)
        XCTAssertEqual(coordinator.maxZoom(), 10, accuracy: 0.0001)
        XCTAssertEqual(coordinator.zoom, 10, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(coordinator.scrollByte, 18_000 + 0.001)

        // Opening a file resets the view.
        coordinator.setSession(left, side: .right)
        XCTAssertEqual(coordinator.zoom, 1)
        XCTAssertEqual(coordinator.scrollByte, 0)
        left.cancel()
        right.cancel()
    }

    func testSmallFileAlreadyFillsHeightAndCannotZoomOut() throws {
        let coordinator = RenderCoordinator()
        let reader = ReadCoordinator()
        let small = try makeSession(size: 500, slot: 0, coordinator: reader)
        coordinator.setSession(small, side: .left)
        coordinator.updateCanvas(width: 800, height: 1000)
        XCTAssertEqual(coordinator.maxZoom(), 1)
        coordinator.zoom(by: 4, anchorFraction: 0.5)
        XCTAssertEqual(coordinator.zoom, 1)
        XCTAssertEqual(coordinator.scrollByte, 0)
        small.cancel()
    }
}
