import AppKit
import MetalKit
import SwiftUI
import VBDCore

final class InteractiveMTKView: MTKView {
    var handleScroll: ((_ deltaY: Double, _ precise: Bool, _ zoomModifier: Bool, _ anchorFraction: Double) -> Void)?
    var handleMagnify: ((_ magnification: Double, _ anchorFraction: Double) -> Void)?
    var onDrop: ((_ side: Side, _ urls: [URL]) -> Void)?
    var onHover: ((Double?) -> Void)?
    var paneSide: Side?
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        registerForDraggedTypes([.fileURL])
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?(anchorFraction(for: event))
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
    }

    private func anchorFraction(for event: NSEvent) -> Double {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.height > 0 else { return 0.5 }
        let yTop = bounds.height - point.y
        return Double(yTop / bounds.height)
    }

    override func scrollWheel(with event: NSEvent) {
        let fraction = anchorFraction(for: event)
        let delta = Double(event.scrollingDeltaY)
        let zoomModifier = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option)
        handleScroll?(delta, event.hasPreciseScrollingDeltas, zoomModifier, fraction)
    }

    override func magnify(with event: NSEvent) {
        handleMagnify?(Double(event.magnification), anchorFraction(for: event))
    }

    // MARK: Drag & drop of one or two files

    private func readFileURLs(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) ?? []
        var urls: [URL] = []
        for object in objects {
            if let url = object as? URL {
                urls.append(url)
            } else if let nsURL = object as? NSURL {
                urls.append(nsURL as URL)
            }
        }
        return urls
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        readFileURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        readFileURLs(sender).isEmpty ? [] : .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !readFileURLs(sender).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = readFileURLs(sender)
        guard !urls.isEmpty else { return false }
        let point = convert(sender.draggingLocation, from: nil)
        let side: Side = paneSide ?? (point.x < bounds.width / 2 ? .left : .right)
        onDrop?(side, urls)
        return true
    }
}

struct MetalViewRepresentable: NSViewRepresentable {
    let side: Side
    let coordinator: RenderCoordinator
    let onDrop: (Side, [URL]) -> Void

    final class Holder {
        var renderer: MetalRenderer?
    }

    func makeCoordinator() -> Holder {
        Holder()
    }

    func makeNSView(context: Context) -> InteractiveMTKView {
        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("Visual Binary Diff requires a Metal-capable Apple Silicon Mac")
        }
        let view = InteractiveMTKView(frame: .zero, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 236.0 / 255.0,
                                        green: 236.0 / 255.0,
                                        blue: 240.0 / 255.0,
                                        alpha: 1.0)
        view.framebufferOnly = true
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = true
        view.wantsLayer = true

        let renderer = MetalRenderer(device: device, coordinator: coordinator, onlySide: side)
        context.coordinator.renderer = renderer
        view.delegate = renderer
        view.paneSide = side
        view.onDrop = onDrop
        view.onHover = { [weak coordinator] fraction in
            coordinator?.hoverFraction = fraction
        }

        view.handleScroll = { [weak coordinator, weak view] deltaY, precise, zoomModifier, fraction in
            guard let coordinator = coordinator, let view = view else { return }
            if zoomModifier {
                let factor = exp(deltaY * (precise ? 0.012 : 0.08))
                coordinator.zoom(by: factor, anchorFraction: fraction)
            } else {
                guard coordinator.maxSize > 0 else { return }
                let visible = Double(coordinator.maxSize) / coordinator.zoom
                let points = precise ? deltaY : deltaY * 12.0
                let height = max(1.0, Double(view.bounds.height))
                coordinator.pan(byByteDelta: -points * visible / height)
            }
        }
        view.handleMagnify = { [weak coordinator] magnification, fraction in
            coordinator?.zoom(by: exp(magnification), anchorFraction: fraction)
        }
        return view
    }

    func updateNSView(_ nsView: InteractiveMTKView, context: Context) {
        nsView.onDrop = onDrop
    }
}
