import Foundation
public enum Side: Int, CaseIterable, Sendable {
    case left = 0
    case right = 1
}

/// Shared view state between SwiftUI controls and the Metal renderer.
/// All access happens on the main thread (gestures, renderer draw, timer).
public final class RenderCoordinator {
    public var left: FileSession?
    public var right: FileSession?
    public var zoom: Double = 1
    public var scrollByte: Double = 0

    /// Drawable size of the Metal canvas in physical pixels.
    public private(set) var canvasWidthPx: Int = 0
    public private(set) var canvasHeightPx: Int = 0

    /// Filled in by the renderer for the status bar.
    public var diffKnownBlocks: Int = 0
    /// Total differing blocks (changed + additional).
    public var diffCount: Int = 0
    /// Blocks present in both files whose content differs.
    public var diffChangedBlocks: Int = 0
    /// Blocks present only in the larger file.
    public var diffAdditionalBlocks: Int = 0

    /// Vertical pointer position over the canvas (0 = top, 1 = bottom) for the
    /// contextual byte readout, or nil when the pointer is outside the canvas.
    public var hoverFraction: Double?

    public var maxSize: Int64 {
        max(left?.size ?? 0, right?.size ?? 0)
    }

    public var hasAnyFile: Bool {
        left != nil || right != nil
    }

    public init() {}

    public func session(_ side: Side) -> FileSession? {
        side == .left ? left : right
    }

    public func setSession(_ session: FileSession?, side: Side) {
        if side == .left { left = session } else { right = session }
        zoom = 1
        scrollByte = 0
        diffKnownBlocks = 0
        diffCount = 0
        diffChangedBlocks = 0
        diffAdditionalBlocks = 0
    }

    public func updateCanvas(width: Int, height: Int) {
        guard width != canvasWidthPx || height != canvasHeightPx else { return }
        canvasWidthPx = width
        canvasHeightPx = height
        clampZoom()
        clampScroll()
    }

    public func maxZoom() -> Double {
        let size = Double(maxSize)
        guard size > 0, canvasHeightPx > 0 else { return 1 }
        return max(1.0, size / Double(canvasHeightPx))
    }

    public func clampZoom() {
        let maxZ = maxZoom()
        if zoom < 1 { zoom = 1 }
        if zoom > maxZ { zoom = maxZ }
    }

    public func clampScroll() {
        let size = Double(maxSize)
        guard size > 0 else { scrollByte = 0; return }
        let visible = size / zoom
        let maxScroll = max(0, size - visible)
        if scrollByte < 0 { scrollByte = 0 }
        if scrollByte > maxScroll { scrollByte = maxScroll }
    }

    /// Zoom by `factor` keeping the world byte under `anchorFraction`
    /// (0 = top of canvas, 1 = bottom) fixed.
    public func zoom(by factor: Double, anchorFraction: Double) {
        let size = Double(maxSize)
        guard size > 0, factor > 0, factor.isFinite else { return }
        let f = min(max(anchorFraction, 0), 1)
        let oldVisible = size / zoom
        let world = scrollByte + f * oldVisible
        let newZoom = min(max(zoom * factor, 1), maxZoom())
        zoom = newZoom
        let newVisible = size / newZoom
        scrollByte = world - f * newVisible
        clampScroll()
    }

    /// Positive delta moves the viewport toward larger byte offsets.
    public func pan(byByteDelta delta: Double) {
        guard delta.isFinite else { return }
        scrollByte += delta
        clampScroll()
    }

    public func resetView() {
        zoom = 1
        scrollByte = 0
    }
}
