import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import VBDCore

struct FileDisplayInfo: Equatable {
    var id: UUID?
    var name: String = ""
    var path: String = ""
    var kind: String = ""
    var size: Int64 = 0
    var hashHex: String?
    var state: ReadState?
    var errorMessage: String?

    static let empty = FileDisplayInfo()

    var isEmpty: Bool { id == nil }

    init(id: UUID? = nil,
         name: String = "",
         path: String = "",
         kind: String = "",
         size: Int64 = 0,
         hashHex: String? = nil,
         state: ReadState? = nil,
         errorMessage: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.hashHex = hashHex
        self.state = state
        self.errorMessage = errorMessage
    }

    init(session: FileSession) {
        let info = session.snapshot()
        self.id = info.id
        self.name = info.name
        self.path = info.path
        self.kind = ViewModel.fileKind(for: info.url)
        self.size = info.size
        self.hashHex = info.sha256Hex
        self.state = info.state
        self.errorMessage = info.errorMessage
    }
}

final class ViewModel: ObservableObject {
    @Published var leftInfo = FileDisplayInfo.empty
    @Published var rightInfo = FileDisplayInfo.empty
    @Published var statusText = "Waiting for files — open or drop a file into either column"
    @Published var leftSpeedText = "—"
    @Published var rightSpeedText = "—"
    @Published private(set) var canResetView = false
    @Published private(set) var hasFiles = false
    @Published private(set) var canSwap = false

    let coordinator = RenderCoordinator()
    private let readCoordinator = ReadCoordinator()
    private var leftSession: FileSession?
    private var rightSession: FileSession?
    private var leftOpenError: String?
    private var rightOpenError: String?
    private var timer: Timer?
    private let relationQueue = DispatchQueue(label: "vbd.file.relation", qos: .userInitiated)
    private var relationCacheKey: String?
    private var relationCacheValue: FileRelation?
    private var relationPendingKey: String?

    init() {
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    deinit {
        timer?.invalidate()
    }

    func openPanel(side: Side) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        if panel.runModal() == .OK, let url = panel.url {
            open(url: url, side: side)
        }
    }

    func open(url: URL, side: Side) {
        relationCacheKey = nil
        relationCacheValue = nil
        relationPendingKey = nil
        let old = side == .left ? leftSession : rightSession
        old?.cancel()
        if side == .left {
            leftSession = nil
            leftOpenError = nil
        } else {
            rightSession = nil
            rightOpenError = nil
        }
        coordinator.setSession(nil, side: side)

        do {
            let session = try FileSession(url: url, slot: side.rawValue, coordinator: readCoordinator)
            if side == .left {
                leftSession = session
            } else {
                rightSession = session
            }
            coordinator.setSession(session, side: side)
        } catch {
            let message = error.localizedDescription
            if side == .left {
                leftOpenError = message
            } else {
                rightOpenError = message
            }
        }
        refresh()
    }

    /// Called when the SHA-256 text in a file header is double-clicked.
    /// Opens a comparison window only if the clipboard contains a SHA-256-like
    /// hex string after whitespace is removed.
    func compareHashWithClipboard(side: Side) {
        guard let session = side == .left ? leftSession : rightSession,
              let fileHash = session.snapshot().sha256Hex else { return }
        guard let text = NSPasteboard.general.string(forType: .string),
              let clipboardHash = HashText.normalizedClipboardHash(text) else { return }
        HashComparisonWindowManager.shared.show(fileHash: fileHash, clipboardHash: clipboardHash)
    }

    func handleDrop(side: Side, urls: [URL]) {
        guard !urls.isEmpty else { return }
        if urls.count >= 2 {
            open(url: urls[0], side: .left)
            open(url: urls[1], side: .right)
        } else {
            open(url: urls[0], side: side)
        }
    }

    func refresh() {
        let leftSnapshot = leftSession?.snapshot()
        let rightSnapshot = rightSession?.snapshot()

        var newLeft = FileDisplayInfo.empty
        if let snapshot = leftSnapshot {
            newLeft = FileDisplayInfo(id: snapshot.id,
                                      name: snapshot.name,
                                      path: snapshot.path,
                                      kind: Self.fileKind(for: snapshot.url),
                                      size: snapshot.size,
                                      hashHex: snapshot.sha256Hex,
                                      state: snapshot.state,
                                      errorMessage: snapshot.errorMessage)
        } else if let error = leftOpenError {
            newLeft = FileDisplayInfo(errorMessage: error)
        }

        var newRight = FileDisplayInfo.empty
        if let snapshot = rightSnapshot {
            newRight = FileDisplayInfo(id: snapshot.id,
                                       name: snapshot.name,
                                       path: snapshot.path,
                                       kind: Self.fileKind(for: snapshot.url),
                                       size: snapshot.size,
                                       hashHex: snapshot.sha256Hex,
                                       state: snapshot.state,
                                       errorMessage: snapshot.errorMessage)
        } else if let error = rightOpenError {
            newRight = FileDisplayInfo(errorMessage: error)
        }

        if leftInfo != newLeft { leftInfo = newLeft }
        if rightInfo != newRight { rightInfo = newRight }

        let leftSpeed = speedText(leftSnapshot)
        let rightSpeed = speedText(rightSnapshot)
        if leftSpeedText != leftSpeed { leftSpeedText = leftSpeed }
        if rightSpeedText != rightSpeed { rightSpeedText = rightSpeed }

        let newStatus = statusText(left: leftSnapshot, right: rightSnapshot, leftError: leftOpenError, rightError: rightOpenError)
        if statusText != newStatus { statusText = newStatus }

        let resetPossible = coordinator.zoom > 1.0001 || coordinator.scrollByte > 0.0001
        if canResetView != resetPossible { canResetView = resetPossible }
        let anyFiles = leftSession != nil || rightSession != nil
        if hasFiles != anyFiles { hasFiles = anyFiles }
        let swapPossible = leftSession != nil && rightSession != nil
        if canSwap != swapPossible { canSwap = swapPossible }

    }

    static func fileKind(for url: URL) -> String {
        let ext = url.pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return "File" }
        if let description = type.localizedDescription, !description.isEmpty {
            return description.prefix(1).uppercased() + description.dropFirst()
        }
        return "File"
    }

    /// Swaps the two files. Reading restarts because file sessions are tied to
    /// their left/right coordinator slots.
    func swapSides() {
        guard canSwap, let leftURL = leftSession?.url, let rightURL = rightSession?.url else { return }
        leftSession?.cancel()
        rightSession?.cancel()
        leftSession = nil
        rightSession = nil
        leftOpenError = nil
        rightOpenError = nil
        relationCacheKey = nil
        relationCacheValue = nil
        relationPendingKey = nil
        coordinator.setSession(nil, side: .left)
        coordinator.setSession(nil, side: .right)
        open(url: rightURL, side: .left)
        open(url: leftURL, side: .right)
        refresh()
    }

    // MARK: - View commands

    func zoomIn() {
        coordinator.zoom(by: 1.5, anchorFraction: 0.5)
        refreshViewCommandState()
    }

    func zoomOut() {
        coordinator.zoom(by: 1.0 / 1.5, anchorFraction: 0.5)
        refreshViewCommandState()
    }

    func resetView() {
        coordinator.resetView()
        refreshViewCommandState()
    }

    private func refreshViewCommandState() {
        let resetPossible = coordinator.zoom > 1.0001 || coordinator.scrollByte > 0.0001
        if canResetView != resetPossible { canResetView = resetPossible }
    }

    private func speedText(_ info: SessionInfo?) -> String {
        guard let info, case .reading = info.state else { return "—" }
        return Format.speed(info.speedBytesPerSecond)
    }

    /// Exact file relation, computed once after both files complete on a
    /// background queue. Comparing a partial final block may need to re-read
    /// data from disk, so this must never run on the main thread.
    private func cachedRelation(left: FileSession, right: FileSession) -> FileRelation? {
        let key = left.id.uuidString + "|" + right.id.uuidString
        if relationCacheKey == key { return relationCacheValue }
        if relationPendingKey != key {
            relationPendingKey = key
            relationQueue.async { [weak self] in
                let value = FileComparer.relation(left: left, right: right)
                DispatchQueue.main.async {
                    guard let self = self, self.relationPendingKey == key else { return }
                    self.relationPendingKey = nil
                    if let value = value {
                        self.relationCacheKey = key
                        self.relationCacheValue = value
                        self.refresh()
                    }
                }
            }
        }
        return nil
    }

    private func completionSummary() -> String {
        let changed = coordinator.diffChangedBlocks
        let additional = coordinator.diffAdditionalBlocks
        if changed == 0 && additional == 0 {
            return "Done — files differ"
        }
        let changedText = Format.bytes(Int64(changed))
        let additionalText = Format.bytes(Int64(additional))
        if changed > 0 && additional > 0 {
            return "Done — \(changedText) changed · \(additionalText) additional 64 KiB blocks"
        }
        if changed > 0 {
            let unit = changed == 1 ? "64 KiB block" : "64 KiB blocks"
            return "Done — \(changedText) differing \(unit)"
        }
        let unit = additional == 1 ? "64 KiB block" : "64 KiB blocks"
        return "Done — \(additionalText) additional \(unit)"
    }

    private func statusText(left: SessionInfo?, right: SessionInfo?, leftError: String?, rightError: String?) -> String {
        let lMessage = leftError ?? left?.errorMessage
        let rMessage = rightError ?? right?.errorMessage
        if let lMessage = lMessage, let rMessage = rMessage {
            return "Error — left: \(lMessage) · right: \(rMessage)"
        }
        if let lMessage = lMessage {
            return "Error — left: \(lMessage)"
        }
        if let rMessage = rMessage {
            return "Error — right: \(rMessage)"
        }
        guard left != nil || right != nil else {
            return "Waiting for files — open or drop a file into either column"
        }
        let lReading: Bool
        if let left = left, case .reading = left.state { lReading = true } else { lReading = false }
        let rReading: Bool
        if let right = right, case .reading = right.state { rReading = true } else { rReading = false }
        if lReading || rReading {
            return "Reading…"
        }
        let lComplete = left.map { $0.state == .complete } ?? false
        let rComplete = right.map { $0.state == .complete } ?? false
        if lComplete && rComplete {
            if let leftSession = leftSession, let rightSession = rightSession {
                if let relation = cachedRelation(left: leftSession, right: rightSession) {
                    switch relation {
                    case .identical:
                        return "Done — files are identical"
                    case let .prefixMatch(extraBytes):
                        let largerSide = leftSession.size > rightSession.size ? "left" : "right"
                        return "Done — identical for all bytes of the smaller file; \(largerSide) is \(Format.humanBytes(extraBytes)) larger"
                    case .different:
                        return completionSummary()
                    }
                }
                if coordinator.diffCount == 0 {
                    return "Done — files are identical"
                }
                return completionSummary()
            }
            return "Done reading — open or drop a second file to compare"
        }
        if lComplete && right == nil {
            return "Done reading left — open or drop a file on the right to compare"
        }
        if rComplete && left == nil {
            return "Done reading right — open or drop a file on the left to compare"
        }
        return "Done"
    }
}
