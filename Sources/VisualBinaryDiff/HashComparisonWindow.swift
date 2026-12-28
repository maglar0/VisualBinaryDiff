import AppKit
import SwiftUI
import VBDCore

private extension Color {
    static func hashMatch(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.25, green: 0.82, blue: 0.43)
            : Color(red: 0.02, green: 0.56, blue: 0.23)
    }

    static func hashMismatch(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 1.00, green: 0.38, blue: 0.38)
            : Color(red: 0.85, green: 0.12, blue: 0.12)
    }
}

private struct HashCharacterRow: View {
    let text: String
    let other: String
    @Environment(\.colorScheme) private var colorScheme

    private var characters: [Character] { Array(text) }
    private var otherCharacters: [Character] { Array(other) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<characters.count, id: \.self) { index in
                let equal = index < otherCharacters.count
                    && HashText.charactersMatch(characters[index], otherCharacters[index])
                Text(String(characters[index]))
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(equal ? Color.hashMatch(colorScheme) : Color.hashMismatch(colorScheme))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

struct HashComparisonView: View {
    let fileHash: String
    let clipboardHash: String
    let onOK: () -> Void
    @Environment(\.colorScheme) private var colorScheme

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
                        .foregroundStyle(identical ? Color.hashMatch(colorScheme) : Color.hashMismatch(colorScheme))
                    Text(identical ? "Identical" : "Different")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(identical ? Color.hashMatch(colorScheme) : Color.hashMismatch(colorScheme))
                }
                Spacer(minLength: 12)
                NativeDefaultButton(title: "OK", action: onOK)
            }
        }
        .padding(20)
        .frame(width: 640, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func hashSection(title: String, text: String, other: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HashCharacterRow(text: text, other: other)
        }
    }
}

/// A real AppKit rounded push button configured as the window's default
/// button. It gets the standard macOS accent-filled bezel and Return-key
/// behavior instead of SwiftUI's non-native prominent button rendering.
private struct NativeDefaultButton: NSViewRepresentable {
    let title: String
    let action: () -> Void

    final class Coordinator: NSObject {
        var action: (() -> Void)?

        @objc func clicked(_ sender: NSButton) {
            action?()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.setButtonType(.momentaryPushIn)
        button.isBordered = true
        button.keyEquivalent = "\r"
        button.keyEquivalentModifierMask = []
        context.coordinator.action = action
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.action = action
        if nsView.title != title {
            nsView.title = title
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        let fitting = nsView.fittingSize
        return CGSize(width: max(fitting.width, 68), height: max(fitting.height, 28))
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
