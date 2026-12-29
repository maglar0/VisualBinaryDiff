import AppKit
import Foundation
import Metal
import MetalKit
import simd
import VBDCore

struct PaneUniforms {
    var startByte: UInt64
    var fileSize: UInt64
    var availableBytes: UInt64
    var totalBlocks: UInt64
    var knownBlocks: UInt64
    var viewportSize: SIMD2<Float>
    var paneOrigin: SIMD2<Float>
    var paneSize: SIMD2<Float>
    var bytesPerPixel: Float
    var maxLevel: Int32
    var hasFile: Int32
    var hasDiff: Int32
    var cornerRadius: Float = 0
    var contentInset: Float = 0
    var backgroundColor: SIMD4<Float> = SIMD4<Float>(248.0 / 255.0, 248.0 / 255.0, 250.0 / 255.0, 1.0)
    var gapColor: SIMD4<Float> = SIMD4<Float>(236.0 / 255.0, 236.0 / 255.0, 240.0 / 255.0, 1.0)
    var contentMarginX: Float = 0
    var contentMarginY: Float = 0
    var indicatorInset: Float = 0
}

struct LevelMeta {
    var countOffset: UInt64
    var hashOffset: UInt64
    var nodeCount: UInt64
    var span: UInt64
}

private struct BoundFile {
    let id: UUID
    let session: FileSession
    let countsBuffer: MTLBuffer?
    let levelsBuffer: MTLBuffer
    let levelMetas: [LevelMeta]
}

final class MetalRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let overviewPipeline: MTLRenderPipelineState
    private let detailPipeline: MTLRenderPipelineState
    private let coordinator: RenderCoordinator
    /// When set, this renderer draws only that pane into its own view (one
    /// half of the native split view).
    private let onlySide: Side?

    private let dummyCounts: MTLBuffer
    private let dummyDiff: MTLBuffer
    private let dummyLevels: MTLBuffer
    private let placeholderTexture: MTLTexture

    private var leftBinding: BoundFile?
    private var rightBinding: BoundFile?

    private var diffBuffer: MTLBuffer?
    private var additionalBuffer: MTLBuffer?
    private var diffCapacityBlocks = 0
    private var diffLeftID: UUID?
    private var diffRightID: UUID?
    private var diffComputedKnown = 0

    private var placeholderRGB: (UInt8, UInt8, UInt8)
    private var detailEngine: DetailEngine?
    private var detailGeneration = 0
    private var detailSignature: DetailSignature?
    private var detailLeftTexture: MTLTexture?
    private var detailRightTexture: MTLTexture?
    private var detailTexturesSignature: DetailSignature?

    init(device: MTLDevice, coordinator: RenderCoordinator, onlySide: Side? = nil) {
        self.device = device
        self.coordinator = coordinator
        self.onlySide = onlySide
        guard let queue = device.makeCommandQueue() else {
            fatalError("Could not create a Metal command queue")
        }
        self.commandQueue = queue

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: ShaderSource.overview, options: nil)
        } catch {
            fatalError("Could not compile Metal shaders: \(error)")
        }
        guard let vertexFunction = library.makeFunction(name: "paneVertex"),
              let overviewFragment = library.makeFunction(name: "overviewFragment"),
              let detailFragment = library.makeFunction(name: "detailFragment") else {
            fatalError("Could not find Metal shader functions")
        }

        func makePipeline(_ fragment: MTLFunction) -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            do {
                return try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                fatalError("Could not create Metal render pipeline: \(error)")
            }
        }
        self.overviewPipeline = makePipeline(overviewFragment)
        self.detailPipeline = makePipeline(detailFragment)

        guard let counts = device.makeBuffer(length: 512, options: .storageModeShared),
              let diff = device.makeBuffer(length: 16, options: .storageModeShared),
              let levels = device.makeBuffer(length: MemoryLayout<LevelMeta>.stride * 2, options: .storageModeShared) else {
            fatalError("Could not allocate Metal helper buffers")
        }
        self.dummyCounts = counts
        self.dummyDiff = diff
        self.dummyLevels = levels

        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                        width: 1,
                                                                        height: 1,
                                                                        mipmapped: false)
        textureDescriptor.usage = .shaderRead
        textureDescriptor.storageMode = .shared
        guard let placeholder = device.makeTexture(descriptor: textureDescriptor) else {
            fatalError("Could not allocate placeholder texture")
        }
        var pixel: [UInt8] = [248, 248, 250, 255]
        placeholder.replace(region: MTLRegionMake2D(0, 0, 1, 1),
                            mipmapLevel: 0,
                            withBytes: &pixel,
                            bytesPerRow: 4)
        self.placeholderTexture = placeholder
        self.placeholderRGB = (248, 248, 250)

        super.init()
        detailEngine = DetailEngine { [weak self] result in
            self?.makeTexturesAndDeliver(result)
        }
    }

    // MARK: - Bindings

    private func makeBinding(_ session: FileSession) -> BoundFile {
        let store = session.store
        let metas = store.levels.map {
            LevelMeta(countOffset: UInt64($0.countsOffset),
                      hashOffset: UInt64($0.hashesOffset),
                      nodeCount: UInt64($0.nodeCount),
                      span: UInt64($0.span))
        }
        var levelsBuffer: MTLBuffer
        if !metas.isEmpty,
           let buffer = device.makeBuffer(bytes: metas,
                                          length: MemoryLayout<LevelMeta>.stride * metas.count,
                                          options: .storageModeShared) {
            levelsBuffer = buffer
        } else {
            levelsBuffer = dummyLevels
        }
        var countsBuffer: MTLBuffer?
        if let pointer = store.countsPointer, store.countsByteCount > 0 {
            countsBuffer = device.makeBuffer(bytesNoCopy: pointer,
                                             length: store.countsByteCount,
                                             options: .storageModeShared,
                                             deallocator: nil)
        }
        return BoundFile(id: session.id,
                         session: session,
                         countsBuffer: countsBuffer,
                         levelsBuffer: levelsBuffer,
                         levelMetas: metas)
    }

    private func syncBindings() {
        let left = coordinator.left
        if leftBinding?.id != left?.id {
            leftBinding = left.map { makeBinding($0) }
        }
        let right = coordinator.right
        if rightBinding?.id != right?.id {
            rightBinding = right.map { makeBinding($0) }
        }
    }

    /// Updates the per-block diff prefix sums and returns how many leading
    /// blocks have a known diff status. Also updates coordinator summary values.
    private func syncDiff() -> Int {
        let left = coordinator.left
        let right = coordinator.right
        if left?.id != diffLeftID || right?.id != diffRightID {
            diffLeftID = left?.id
            diffRightID = right?.id
            diffComputedKnown = 0
            if let left = left, let right = right {
                diffCapacityBlocks = max(left.blockCount, right.blockCount)
                if diffCapacityBlocks > 0 {
                    let length = (diffCapacityBlocks + 1) * MemoryLayout<UInt32>.stride
                    diffBuffer = device.makeBuffer(length: length, options: .storageModeShared)
                    additionalBuffer = device.makeBuffer(length: length, options: .storageModeShared)
                } else {
                    diffBuffer = nil
                    additionalBuffer = nil
                }
                if let buffer = diffBuffer {
                    buffer.contents().bindMemory(to: UInt32.self, capacity: diffCapacityBlocks + 1)[0] = 0
                }
                if let buffer = additionalBuffer {
                    buffer.contents().bindMemory(to: UInt32.self, capacity: diffCapacityBlocks + 1)[0] = 0
                }
            } else {
                diffCapacityBlocks = 0
                diffBuffer = nil
                additionalBuffer = nil
            }
            coordinator.diffKnownBlocks = 0
            coordinator.diffCount = 0
            coordinator.diffChangedBlocks = 0
            coordinator.diffAdditionalBlocks = 0
        }

        guard let left = left, let right = right,
              let buffer = diffBuffer, let addedBuffer = additionalBuffer else {
            coordinator.diffKnownBlocks = 0
            coordinator.diffCount = 0
            coordinator.diffChangedBlocks = 0
            coordinator.diffAdditionalBlocks = 0
            return 0
        }

        let lp = left.blockProgress()
        let rp = right.blockProgress()
        let NL = left.blockCount
        let NR = right.blockCount
        let known: Int
        if lp.allReady && rp.allReady {
            known = max(NL, NR)
        } else if lp.allReady {
            known = rp.completed
        } else if rp.allReady {
            known = lp.completed
        } else {
            known = min(lp.completed, rp.completed)
        }
        let clampedKnown = min(known, diffCapacityBlocks)
        let capacity = diffCapacityBlocks + 1
        let prefix = buffer.contents().bindMemory(to: UInt32.self, capacity: capacity)
        let addedPrefix = addedBuffer.contents().bindMemory(to: UInt32.self, capacity: capacity)
        if clampedKnown < diffComputedKnown {
            diffComputedKnown = 0
            prefix[0] = 0
            addedPrefix[0] = 0
        }
        if clampedKnown > diffComputedKnown {
            let lh = left.store.hashesPointer.map { UnsafeRawPointer($0) }
            let rh = right.store.hashesPointer.map { UnsafeRawPointer($0) }
            // Blocks below this limit have both block and superblock hashes ready.
            let commonBuilt = min(lp.completed, rp.completed, NL, NR, clampedKnown)
            let maxSharedLevel = min(left.store.levels.count, right.store.levels.count) - 1
            var i = diffComputedKnown
            while i < clampedKnown {
                // Fast path: an aligned superblock whose "hash of hashes" is
                // equal means every leaf block in it is equal.
                if i < commonBuilt, lh != nil, rh != nil, maxSharedLevel >= 1 {
                    var chosenLevel = 0
                    var level = maxSharedLevel
                    while level >= 1 {
                        let span = left.store.levels[level].span
                        if i % span == 0 && i + span <= commonBuilt {
                            chosenLevel = level
                            break
                        }
                        level -= 1
                    }
                    if chosenLevel >= 1 {
                        let span = left.store.levels[chosenLevel].span
                        let node = i / span
                        let lhBlock = left.store.hash(level: chosenLevel, node: node)
                        let rhBlock = right.store.hash(level: chosenLevel, node: node)
                        if memcmp(lhBlock, rhBlock, 16) == 0 {
                            let changedValue = prefix[i]
                            let addedValue = addedPrefix[i]
                            let end = i + span
                            var j = i + 1
                            while j <= end {
                                prefix[j] = changedValue
                                addedPrefix[j] = addedValue
                                j += 1
                            }
                            i = end
                            continue
                        }
                    }
                }
                var changed = false
                var additional = false
                if i >= NL || i >= NR {
                    // This block exists in only the larger file.
                    additional = true
                } else if let lh = lh, let rh = rh {
                    changed = memcmp(lh.advanced(by: i * 16), rh.advanced(by: i * 16), 16) != 0
                } else {
                    changed = true
                }
                prefix[i + 1] = prefix[i] + (changed ? 1 : 0)
                addedPrefix[i + 1] = addedPrefix[i] + (additional ? 1 : 0)
                i += 1
            }
            diffComputedKnown = clampedKnown
        }
        coordinator.diffKnownBlocks = clampedKnown
        let changedCount = Int(prefix[clampedKnown])
        let additionalCount = Int(addedPrefix[clampedKnown])
        coordinator.diffChangedBlocks = changedCount
        coordinator.diffAdditionalBlocks = additionalCount
        coordinator.diffCount = changedCount + additionalCount
        return clampedKnown
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Canvas size is picked up in draw(in:).
    }

    private func resolvedWindowBackground(for appearance: NSAppearance) -> SIMD4<Float> {
        var result = SIMD4<Float>(236.0 / 255.0, 236.0 / 255.0, 240.0 / 255.0, 1.0)
        appearance.performAsCurrentDrawingAppearance {
            if let color = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) {
                result = SIMD4<Float>(Float(color.redComponent),
                                      Float(color.greenComponent),
                                      Float(color.blueComponent),
                                      1.0)
            }
        }
        return result
    }

    private func updatePlaceholderIfNeeded(background: SIMD4<Float>) {
        let r = UInt8(clamping: Int((background.x * 255.0).rounded()))
        let g = UInt8(clamping: Int((background.y * 255.0).rounded()))
        let b = UInt8(clamping: Int((background.z * 255.0).rounded()))
        if placeholderRGB.0 == r && placeholderRGB.1 == g && placeholderRGB.2 == b { return }
        var pixel: [UInt8] = [r, g, b, 255]
        placeholderTexture.replace(region: MTLRegionMake2D(0, 0, 1, 1),
                                   mipmapLevel: 0,
                                   withBytes: &pixel,
                                   bytesPerRow: 4)
        placeholderRGB = (r, g, b)
    }

    func draw(in view: MTKView) {
        let drawableWidth = Int(view.drawableSize.width)
        let drawableHeight = Int(view.drawableSize.height)
        guard drawableWidth > 0, drawableHeight > 0 else { return }

        let scale = view.bounds.width > 0 ? Double(drawableWidth) / Double(view.bounds.width) : 2.0
        let singlePane = onlySide != nil
        let gapPx = max(1, Int((12.0 * scale).rounded()))
        let paneWidth = singlePane ? drawableWidth : max(1, (drawableWidth - gapPx) / 2)
        let marginX = min(max(0, Int((Double(LayoutMetrics.contentMarginX) * scale).rounded())),
                          max(0, (paneWidth - 1) / 2))
        let marginY = min(max(0, Int((Double(LayoutMetrics.contentMarginY) * scale).rounded())),
                          max(0, (drawableHeight - 1) / 2))
        let indicatorInset = max(0, Int((Double(LayoutMetrics.indicatorInset) * scale).rounded()))
        let contentHeight = max(1, drawableHeight - 2 * marginY)
        // Zoom is relative to the content area height, not the full column.
        coordinator.updateCanvas(width: paneWidth, height: contentHeight)

        // Follow the system light/dark appearance for the canvas chrome. The
        // heat-map data colors themselves stay unchanged.
        let appearance = view.effectiveAppearance
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let gapColor = resolvedWindowBackground(for: appearance)
        let paneBackground = isDark
            ? SIMD4<Float>(38.0 / 255.0, 38.0 / 255.0, 42.0 / 255.0, 1.0)
            : SIMD4<Float>(248.0 / 255.0, 248.0 / 255.0, 250.0 / 255.0, 1.0)
        view.clearColor = MTLClearColor(red: Double(gapColor.x),
                                        green: Double(gapColor.y),
                                        blue: Double(gapColor.z),
                                        alpha: 1.0)
        updatePlaceholderIfNeeded(background: paneBackground)

        guard let drawable = view.currentDrawable,
              let passDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        syncBindings()
        let knownBlocks = syncDiff()

        let maxSize = coordinator.maxSize
        let zoom = coordinator.zoom
        let bytesPerPixel: Double = maxSize > 0
            ? Double(maxSize) / (Double(contentHeight) * zoom)
            : Double.greatestFiniteMagnitude
        // Byte-level rendering memory-maps and reads the actual files. Do not
        // run it while any file is still being read: on a slow external disk
        // those random reads would compete with the sequential reader (and the
        // overview map already shows the blocks that are ready). The overview
        // shader also handles sub-block rows as a stretched block fallback.
        let detailAllowed: Bool
        if let left = coordinator.left, let right = coordinator.right {
            detailAllowed = left.stateValue() == .complete && right.stateValue() == .complete
        } else if let single = coordinator.left ?? coordinator.right {
            detailAllowed = single.stateValue() == .complete
        } else {
            detailAllowed = false
        }
        let detailMode = maxSize > 0
            && bytesPerPixel < Double(BlockStore.blockSize)
            && detailAllowed

        if detailMode {
            prepareDetail(coordinator: coordinator,
                          paneWidth: paneWidth,
                          height: drawableHeight,
                          maxSize: maxSize,
                          bytesPerPixel: bytesPerPixel,
                          background: paneBackground,
                          marginBackground: gapColor,
                          contentMarginX: marginX,
                          contentMarginY: marginY,
                          indicatorInset: indicatorInset,
                          renderLeft: onlySide == nil || onlySide == .left,
                          renderRight: onlySide == nil || onlySide == .right)
        } else if detailSignature != nil {
            detailSignature = nil
            detailGeneration += 1
            detailTexturesSignature = nil
            detailLeftTexture = nil
            detailRightTexture = nil
        }

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }

        let sideIndices = onlySide.map { [$0.rawValue] } ?? [0, 1]
        for side in sideIndices {
            let isLeft = side == 0
            let binding = isLeft ? leftBinding : rightBinding
            let originX = singlePane ? 0.0 : (isLeft ? 0.0 : Double(drawableWidth - paneWidth))

            var uniforms = PaneUniforms(startByte: 0,
                                        fileSize: 0,
                                        availableBytes: 0,
                                        totalBlocks: 0,
                                        knownBlocks: 0,
                                        viewportSize: SIMD2<Float>(Float(drawableWidth), Float(drawableHeight)),
                                        paneOrigin: SIMD2<Float>(Float(originX), 0),
                                        paneSize: SIMD2<Float>(Float(paneWidth), Float(drawableHeight)),
                                        bytesPerPixel: Float(min(bytesPerPixel, Double(Float.greatestFiniteMagnitude))),
                                        maxLevel: -1,
                                        hasFile: 0,
                                        hasDiff: 0)
            // The split view panes are edge-to-edge rectangles; no rounded
            // card outline or heavy border is drawn around them.
            uniforms.cornerRadius = 0
            uniforms.contentInset = 0
            uniforms.backgroundColor = paneBackground
            uniforms.gapColor = gapColor
            uniforms.contentMarginX = Float(marginX)
            uniforms.contentMarginY = Float(marginY)
            uniforms.indicatorInset = Float(indicatorInset)

            if detailMode {
                encoder.setRenderPipelineState(detailPipeline)
                let texture: MTLTexture
                if let signature = detailTexturesSignature,
                   signature.leftID == detailSignature?.leftID,
                   signature.rightID == detailSignature?.rightID,
                   signature.paneWidth == paneWidth,
                   signature.height == drawableHeight,
                   let existing = isLeft ? detailLeftTexture : detailRightTexture {
                    texture = existing
                } else {
                    texture = placeholderTexture
                }
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
                encoder.setFragmentTexture(texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                continue
            }

            encoder.setRenderPipelineState(overviewPipeline)
            if let binding = binding {
                let progress = binding.session.blockProgress()
                let fileSize = UInt64(max(0, binding.session.size))
                let available = min(fileSize, UInt64(progress.completed) * UInt64(BlockStore.blockSize))
                uniforms.hasFile = 1
                uniforms.fileSize = fileSize
                uniforms.availableBytes = available
                uniforms.totalBlocks = UInt64(binding.session.blockCount)
                uniforms.maxLevel = Int32(binding.levelMetas.count - 1)
                let scroll = max(0.0, coordinator.scrollByte)
                uniforms.startByte = UInt64(scroll.rounded(.down))
                let hasBothFiles = leftBinding != nil && rightBinding != nil
                uniforms.hasDiff = hasBothFiles ? 1 : 0
                if hasBothFiles {
                    uniforms.knownBlocks = UInt64(knownBlocks)
                }
            }

            encoder.setVertexBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
            encoder.setFragmentBuffer(binding?.countsBuffer ?? dummyCounts, offset: 0, index: 1)
            encoder.setFragmentBuffer(diffBuffer ?? dummyDiff, offset: 0, index: 2)
            encoder.setFragmentBuffer(binding?.levelsBuffer ?? dummyLevels, offset: 0, index: 3)
            encoder.setFragmentBuffer(additionalBuffer ?? dummyDiff, offset: 0, index: 4)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Detail rendering

    private func prepareDetail(coordinator: RenderCoordinator,
                               paneWidth: Int,
                               height: Int,
                               maxSize: Int64,
                               bytesPerPixel: Double,
                               background: SIMD4<Float>,
                               marginBackground: SIMD4<Float>,
                               contentMarginX: Int,
                               contentMarginY: Int,
                               indicatorInset: Int,
                               renderLeft: Bool,
                               renderRight: Bool) {
        let left = coordinator.left
        let right = coordinator.right
        let scrollInt = max(0, Int64(coordinator.scrollByte.rounded()))
        func byte(_ value: Float) -> UInt8 {
            UInt8(clamping: Int((value * 255.0).rounded()))
        }
        let signature = DetailSignature(leftID: left?.id,
                                        rightID: right?.id,
                                        leftSize: left?.size ?? 0,
                                        rightSize: right?.size ?? 0,
                                        scrollByte: scrollInt,
                                        bytesPerPixel: bytesPerPixel,
                                        paneWidth: paneWidth,
                                        height: height,
                                        showDiff: left != nil && right != nil,
                                        backgroundRed: byte(background.x),
                                        backgroundGreen: byte(background.y),
                                        backgroundBlue: byte(background.z),
                                        contentMarginX: contentMarginX,
                                        contentMarginY: contentMarginY,
                                        indicatorInset: indicatorInset,
                                        marginBackgroundRed: byte(marginBackground.x),
                                        marginBackgroundGreen: byte(marginBackground.y),
                                        marginBackgroundBlue: byte(marginBackground.z))
        guard signature != detailSignature else { return }
        detailSignature = signature
        detailGeneration += 1
        let generation = detailGeneration
        let request = DetailRequest(generation: generation,
                                    signature: signature,
                                    left: left,
                                    right: right,
                                    renderLeft: renderLeft,
                                    renderRight: renderRight)
        // Always render byte-level detail off the main thread. Small renders
        // are cheap on a worker, but running them inline here would block the
        // GUI on memory-mapped reads from a slow disk.
        detailEngine?.submit(request)
    }

    /// Runs on the detail worker queue: allocate GPU textures and upload the
    /// pixels off the main thread, then hand the finished textures to the main
    /// thread for presentation.
    private func makeTexturesAndDeliver(_ result: DetailResult) {
        guard result.width > 0, result.height > 0 else { return }

        func makeTexture(_ pixels: [UInt8]) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                      width: result.width,
                                                                      height: result.height,
                                                                      mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            pixels.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                texture.replace(region: MTLRegionMake2D(0, 0, result.width, result.height),
                                mipmapLevel: 0,
                                withBytes: base,
                                bytesPerRow: result.width * 4)
            }
            return texture
        }

        let leftTexture: MTLTexture?
        let rightTexture: MTLTexture?
        if !result.leftPixels.isEmpty {
            guard let texture = makeTexture(result.leftPixels) else { return }
            leftTexture = texture
        } else {
            leftTexture = nil
        }
        if !result.rightPixels.isEmpty {
            guard let texture = makeTexture(result.rightPixels) else { return }
            rightTexture = texture
        } else {
            rightTexture = nil
        }
        DispatchQueue.main.async { [weak self] in
            self?.applyDetailTextures(result: result,
                                      leftTexture: leftTexture,
                                      rightTexture: rightTexture)
        }
    }

    private func applyDetailTextures(result: DetailResult,
                                     leftTexture: MTLTexture?,
                                     rightTexture: MTLTexture?) {
        guard result.generation == detailGeneration, result.signature == detailSignature else { return }
        if let leftTexture = leftTexture {
            detailLeftTexture = leftTexture
        }
        if let rightTexture = rightTexture {
            detailRightTexture = rightTexture
        }
        detailTexturesSignature = result.signature
    }
}

enum ShaderSource {
    static let overview = """
    #include <metal_stdlib>
    using namespace metal;

    struct PaneUniforms {
        ulong startByte;
        ulong fileSize;
        ulong availableBytes;
        ulong totalBlocks;
        ulong knownBlocks;
        float2 viewportSize;
        float2 paneOrigin;
        float2 paneSize;
        float bytesPerPixel;
        int maxLevel;
        int hasFile;
        int hasDiff;
        float cornerRadius;
        float contentInset;
        float4 backgroundColor;
        float4 gapColor;
        float contentMarginX;
        float contentMarginY;
        float indicatorInset;
    };

    struct LevelMeta {
        ulong countOffset;
        ulong hashOffset;
        ulong nodeCount;
        ulong span;
    };

    struct VOut {
        float4 position [[position]];
        float2 uv;
    };

    // Signed distance to the rounded-rectangle area available to the
    // heatmap: the pane shape inset by the border stroke width.
    float roundedPaneDistance(float2 local, float2 size, float radius, float inset) {
        float2 halfSize = size * 0.5 - float2(inset);
        float r = max(radius - inset, 0.0);
        r = min(r, min(halfSize.x, halfSize.y));
        float2 p = local - size * 0.5;
        float2 q = abs(p) - (halfSize - float2(r));
        return min(max(q.x, q.y), 0.0) + length(max(q, float2(0.0))) - r;
    }

    vertex VOut paneVertex(uint vid [[vertex_id]],
                           constant PaneUniforms &u [[buffer(0)]]) {
        float2 c = float2(float(vid & 1u), float(vid >> 1u));
        float2 px = u.paneOrigin + c * u.paneSize;
        VOut o;
        o.position = float4(px.x / u.viewportSize.x * 2.0 - 1.0,
                            1.0 - px.y / u.viewportSize.y * 2.0,
                            0.0, 1.0);
        o.uv = c;
        return o;
    }

    // Changed-block weight for one content row (no histogram data needed).
    float changedWeightForRow(uint rowY,
                              constant PaneUniforms &u,
                              device const uint *diffPrefix) {
        if (u.hasFile == 0 || u.totalBlocks == 0 || u.maxLevel < 0 || u.hasDiff == 0) {
            return 0.0;
        }
        float rowoff0 = float(rowY) * u.bytesPerPixel;
        float rowoff1 = float(rowY + 1u) * u.bytesPerPixel;
        ulong rowStart = u.startByte + ulong(rowoff0);
        ulong rowEnd = u.startByte + ulong(rowoff1);
        if (rowEnd <= rowStart) rowEnd = rowStart + 1ul;
        ulong limit = min(u.availableBytes, u.fileSize);
        ulong rs = rowStart;
        ulong re = min(rowEnd, limit);
        if (rs >= re) return 0.0;
        float changed = 0.0;
        ulong firstBlock = rs >> 16;
        ulong lastBlock = (re - 1ul) >> 16;
        if (firstBlock == lastBlock) {
            if (firstBlock < u.knownBlocks) {
                uint d = diffPrefix[firstBlock + 1ul] - diffPrefix[firstBlock];
                changed += float(d) * (float(re - rs) / 65536.0);
            }
        } else {
            if (firstBlock < u.knownBlocks) {
                uint d = diffPrefix[firstBlock + 1ul] - diffPrefix[firstBlock];
                changed += float(d) * (float(((firstBlock + 1ul) << 16) - rs) / 65536.0);
            }
            if (lastBlock < u.knownBlocks) {
                uint d = diffPrefix[lastBlock + 1ul] - diffPrefix[lastBlock];
                changed += float(d) * (float(re - (lastBlock << 16)) / 65536.0);
            }
            ulong da = firstBlock + 1ul;
            ulong db = min(lastBlock, u.knownBlocks);
            if (db > da) {
                changed += float(diffPrefix[db] - diffPrefix[da]);
            }
        }
        return changed;
    }

    bool rowHasChanged(int rowIndex,
                       int contentHeight,
                       constant PaneUniforms &u,
                       device const uint *diffPrefix) {
        if (rowIndex < 0 || rowIndex >= contentHeight) return false;
        return changedWeightForRow(uint(rowIndex), u, diffPrefix) > 1e-5;
    }

    fragment float4 overviewFragment(VOut in [[stage_in]],
                                     constant PaneUniforms &u [[buffer(0)]],
                                     device const uchar *counts [[buffer(1)]],
                                     device const uint *diffPrefix [[buffer(2)]],
                                     device const LevelMeta *levels [[buffer(3)]],
                                     device const uint *additionalPrefix [[buffer(4)]]) {
        const float3 bg = u.backgroundColor.rgb;
        const float3 gap = u.gapColor.rgb;
        const float3 indicatorColor = float3(0.85, 0.25, 0.25);
        float2 local = in.uv * u.paneSize;
        if (roundedPaneDistance(local, u.paneSize, u.cornerRadius, u.contentInset) > 0.0) {
            return float4(gap, 1.0);
        }
        float2 contentMin = float2(u.contentMarginX, u.contentMarginY);
        float2 contentMax = u.paneSize - contentMin;
        float contentW = max(1.0, contentMax.x - contentMin.x);
        float contentH = max(1.0, contentMax.y - contentMin.y);
        int contentHeightInt = max(1, int(contentH));
        bool hasFile = !(u.hasFile == 0 || u.totalBlocks == 0 || u.maxLevel < 0);
        bool insideContent = local.x >= contentMin.x && local.x < contentMax.x
                          && local.y >= contentMin.y && local.y < contentMax.y;

        bool indicatorRow = false;
        bool indicatorFull = false;
        if (hasFile) {
            if (local.y >= contentMin.y && local.y < contentMax.y) {
                int cy = int(floor(local.y - contentMin.y));
                indicatorRow = rowHasChanged(cy - 1, contentHeightInt, u, diffPrefix)
                            || rowHasChanged(cy, contentHeightInt, u, diffPrefix)
                            || rowHasChanged(cy + 1, contentHeightInt, u, diffPrefix);
            } else if (local.y >= contentMin.y - 1.0 && local.y < contentMin.y) {
                indicatorRow = rowHasChanged(0, contentHeightInt, u, diffPrefix);
                indicatorFull = indicatorRow;
            } else if (local.y >= contentMax.y && local.y < contentMax.y + 1.0) {
                indicatorRow = rowHasChanged(contentHeightInt - 1, contentHeightInt, u, diffPrefix);
                indicatorFull = indicatorRow;
            }
        }
        if (!insideContent) {
            float spanStart = u.indicatorInset;
            float spanEnd = u.paneSize.x - u.indicatorInset;
            bool inSpanX = local.x >= spanStart && local.x < spanEnd;
            bool inMarginX = local.x < contentMin.x || local.x >= contentMax.x;
            if (indicatorRow && inSpanX && (indicatorFull || inMarginX)) {
                return float4(indicatorColor, 1.0);
            }
            return float4(gap, 1.0);
        }
        if (!hasFile) {
            return float4(bg, 1.0);
        }
        float2 cl = local - contentMin;
        uint paneW = max(1u, uint(contentW));
        uint paneH = max(1u, uint(contentH));
        uint px = min(uint(max(cl.x, 0.0)), paneW - 1u);
        uint y = min(uint(max(cl.y, 0.0)), paneH - 1u);
        uint bin = min(255u, (px * 256u) / paneW);

        float rowoff0 = float(y) * u.bytesPerPixel;
        float rowoff1 = float(y + 1u) * u.bytesPerPixel;
        ulong rowStart = u.startByte + ulong(rowoff0);
        ulong rowEnd = u.startByte + ulong(rowoff1);
        if (rowEnd <= rowStart) rowEnd = rowStart + 1ul;
        ulong limit = min(u.availableBytes, u.fileSize);
        ulong rs = rowStart;
        ulong re = min(rowEnd, limit);
        if (rs >= re) {
            return float4(bg, 1.0);
        }
        float k = float(re - rs) / 65536.0;
        if (k <= 0.0) {
            return float4(bg, 1.0);
        }
        ulong N = u.totalBlocks;
        float sum = 0.0;
        float changedWeight = 0.0;
        float additionalWeight = 0.0;
        ulong firstBlock = rs >> 16;
        ulong lastBlock = (re - 1ul) >> 16;
        device const ushort *level0 = (device const ushort *)(counts + levels[0].countOffset);

        if (firstBlock == lastBlock) {
            float weight = float(re - rs) / 65536.0;
            sum += float(level0[firstBlock * 256ul + ulong(bin)]) * weight;
            if (u.hasDiff != 0 && firstBlock < u.knownBlocks) {
                uint dc = diffPrefix[firstBlock + 1ul] - diffPrefix[firstBlock];
                uint da = additionalPrefix[firstBlock + 1ul] - additionalPrefix[firstBlock];
                changedWeight += float(dc) * weight;
                additionalWeight += float(da) * weight;
            }
        } else {
            float wFirst = float(((firstBlock + 1ul) << 16) - rs) / 65536.0;
            sum += float(level0[firstBlock * 256ul + ulong(bin)]) * wFirst;
            if (u.hasDiff != 0 && firstBlock < u.knownBlocks) {
                uint dc = diffPrefix[firstBlock + 1ul] - diffPrefix[firstBlock];
                uint da = additionalPrefix[firstBlock + 1ul] - additionalPrefix[firstBlock];
                changedWeight += float(dc) * wFirst;
                additionalWeight += float(da) * wFirst;
            }
            float wLast = float(re - (lastBlock << 16)) / 65536.0;
            sum += float(level0[lastBlock * 256ul + ulong(bin)]) * wLast;
            if (u.hasDiff != 0 && lastBlock < u.knownBlocks) {
                uint dc = diffPrefix[lastBlock + 1ul] - diffPrefix[lastBlock];
                uint da = additionalPrefix[lastBlock + 1ul] - additionalPrefix[lastBlock];
                changedWeight += float(dc) * wLast;
                additionalWeight += float(da) * wLast;
            }

            // Add full interior blocks using the base-8 superblock hierarchy.
            ulong a = firstBlock + 1ul;
            ulong b = lastBlock;
            int maxL = u.maxLevel;
            for (int iter = 0; iter < 256 && a < b; ++iter) {
                int l = maxL;
                while (l > 0) {
                    ulong sp = levels[l].span;
                    ulong actual = min(sp, N - a);
                    if ((a % sp) == 0ul && actual <= (b - a)) break;
                    --l;
                }
                ulong sp = levels[l].span;
                ulong actual = min(sp, N - a);
                ulong node = a / sp;
                device const ushort *pl = (device const ushort *)(counts + levels[l].countOffset);
                sum += float(pl[node * 256ul + ulong(bin)]) * float(actual);
                a += actual;
            }
            if (u.hasDiff != 0) {
                ulong da = firstBlock + 1ul;
                ulong db = min(lastBlock, u.knownBlocks);
                if (db > da) {
                    changedWeight += float(diffPrefix[db] - diffPrefix[da]);
                    additionalWeight += float(additionalPrefix[db] - additionalPrefix[da]);
                }
            }
        }

        float n = max(0.0, sum / k);
        float bright = 230.0 * (1.0 - log2(1.0 + n) / 16.0);
        bright = clamp(bright, 0.0, 230.0);
        float3 color = float3(bright / 255.0);

        // Luminance-preserving tints: blue for data that exists only in the
        // larger file, red for blocks present in both files whose contents
        // differ. Blending toward a tinted copy of the gray value instead of a
        // flat color keeps dark peaks and the distribution pattern visible.
        const float3 additionalTint = float3(0.55, 0.72, 1.00);
        const float3 changedTint = float3(1.00, 0.28, 0.25);
        if (u.hasDiff != 0 && additionalWeight > 1e-5) {
            // Additional data is intentionally much more transparent than
            // changed data so large extra regions remain a subtle tint.
            float c = additionalWeight;
            float opacity;
            if (k <= 1.0) {
                opacity = 0.12;
            } else {
                opacity = 0.12 + 0.20 * max(0.0, (c - 1.0) / (k - 1.0));
                opacity = min(opacity, 0.32);
            }
            color = mix(color, color * additionalTint, opacity);
        }
        if (u.hasDiff != 0 && changedWeight > 1e-5) {
            float c = changedWeight;
            float opacity;
            if (k <= 1.0) {
                opacity = 0.26;
            } else {
                opacity = 0.26 + 0.52 * max(0.0, (c - 1.0) / (k - 1.0));
                opacity = min(opacity, 0.78);
            }
            color = mix(color, color * changedTint, opacity);
        }
        return float4(color, 1.0);
    }

    fragment float4 detailFragment(VOut in [[stage_in]],
                                   constant PaneUniforms &u [[buffer(0)]],
                                   texture2d<float> tex [[texture(0)]]) {
        const float3 gap = u.gapColor.rgb;
        float2 local = in.uv * u.paneSize;
        if (roundedPaneDistance(local, u.paneSize, u.cornerRadius, u.contentInset) > 0.0) {
            return float4(gap, 1.0);
        }
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::nearest);
        float4 c = tex.sample(s, in.uv);
        return float4(c.rgb, 1.0);
    }
    """
}
