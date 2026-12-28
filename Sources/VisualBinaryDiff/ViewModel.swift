import AppKit
import Combine
import Foundation
import VBDCore

struct FileDisplayInfo: Equatable {
    var id: UUID?
    var name: String = ""
    var path: String = ""
    var size: Int64 = 0
    var hashHex: String?
    var state: ReadState?
    var errorMessage: String?

    static let empty = FileDisplayInfo()

    var isEmpty: Bool { id == nil }

    init(id: UUID? = nil,
         name: String = "",
         path: String = "",
         size: Int64 = 0,
         hashHex: String? = nil,
         state: ReadState? = nil,
         errorMessage: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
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

    let coordinator = RenderCoordinator()
    private let readCoordinator = ReadCoordinator()
    private var leftSession: FileSession?
    private var rightSession: FileSession?
    private var leftOpenError: String?
    private var rightOpenError: String?
    private var timer: Timer?
    private var relationCacheKey: String?
    private var relationCacheValue: FileRelation?

    init() {
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // Convenience for launchers and automated checks: files passed on the
        // command line open into the left and right columns.
        let launchPaths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if let first = launchPaths.first {
            open(url: URL(fileURLWithPath: first), side: .left)
            if launchPaths.count > 1 {
                open(url: URL(fileURLWithPath: Array(launchPaths)[1]), side: .right)
            }
        }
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
    }

    private func speedText(_ info: SessionInfo?) -> String {
        guard let info, case .reading = info.state else { return "—" }
        return Format.speed(info.speedBytesPerSecond)
    }

    /// Exact file relation, computed once after both files complete. The
    /// comparison is pure file content and does not change while the same two
    /// sessions are open.
    private func cachedRelation(left: FileSession, right: FileSession) -> FileRelation? {
        let key = left.id.uuidString + "|" + right.id.uuidString
        if relationCacheKey == key { return relationCacheValue }
        guard let value = FileComparer.relation(left: left, right: right) else { return nil }
        relationCacheKey = key
        relationCacheValue = value
        return value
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
                        let count = coordinator.diffCount
                        if count == 0 {
                            return "Done — files differ"
                        }
                        let unit = count == 1 ? "64 KiB block" : "64 KiB blocks"
                        return "Done — \(Format.bytes(Int64(count))) differing \(unit)"
                    }
                }
                let count = coordinator.diffCount
                if count == 0 {
                    return "Done — files are identical"
                }
                let unit = count == 1 ? "64 KiB block" : "64 KiB blocks"
                return "Done — \(Format.bytes(Int64(count))) differing \(unit)"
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
