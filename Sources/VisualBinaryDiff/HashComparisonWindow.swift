import AppKit
import SwiftUI
import VBDCore

private let hashEqualColor = Color(red: 0.02, green: 0.56, blue: 0.23)
private let hashDifferentColor = Color(red: 0.85, green: 0.12, blue: 0.12)
private let hashWindowBackground = Color(red: 242.0 / 255.0, green: 242.0 / 255.0, blue: 245.0 / 255.0)

private struct HashCharacterRow: View {
    let text: String
    let other: String

    private var characters: [Character] { Array(text) }
    private var otherCharacters: [Character] { Array(other) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<characters.count, id: \.self) { index in
                let equal = index < otherCharacters.count
                    && HashText.charactersMatch(characters[index], otherCharacters[index])
                Text(String(characters[index]))
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(equal ? hashEqualColor : hashDifferentColor)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.black.opacity(0.10), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

struct HashComparisonView: View {
    let fileHash: String
    let clipboardHash: String
    let onOK: () -> Void

    private var identical: Bool {
        HashText.hashesMatch(fileHash, clipboardHash)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            hashSection(title: "File SHA-256", text: fileHash, other: clipboardHash)
            hashSection(title: "Clipboard SHA-256", text: clipboardHash, other: fileHash)

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: identical ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(identical ? hashEqualColor : hashDifferentColor)
                    Text(identical ? "Identical" : "Different")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(identical ? hashEqualColor : hashDifferentColor)
                }
                Spacer(minLength: 12)
                Button("OK", action: onOK)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 640, alignment: .leading)
        .background(hashWindowBackground)
        .environment(\.colorScheme, .light)
    }

    private func hashSection(title: String, text: String, other: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(white: 0.38))
            HashCharacterRow(text: text, other: other)
        }
    }
}

final class HashComparisonWindowController: NSWindowController, NSWindowDelegate {
    var onClose: ((HashComparisonWindowController) -> Void)?

    init(fileHash: String, clipboardHash: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 210),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        window.title = "Compare SHA-256"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .aqua)
        super.init(window: window)

        let view = HashComparisonView(fileHash: fileHash, clipboardHash: clipboardHash) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        hosting.setFrameSize(size)
        window.contentView = hosting
        window.setContentSize(size)
        window.center()
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        onClose?(self)
    }
}

final class HashComparisonWindowManager {
    static let shared = HashComparisonWindowManager()
    private var controllers: [HashComparisonWindowController] = []

    private init() {}

    func show(fileHash: String, clipboardHash: String) {
        let controller = HashComparisonWindowController(fileHash: fileHash, clipboardHash: clipboardHash)
        controller.onClose = { [weak self] closed in
            self?.controllers.removeAll { $0 === closed }
        }
        controllers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
