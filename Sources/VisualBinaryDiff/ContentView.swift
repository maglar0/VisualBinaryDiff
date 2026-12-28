import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VBDCore

private let horizontalPadding: CGFloat = 16

struct ContentView: View {
    @ObservedObject var viewModel: ViewModel

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                FileColumnView(side: .left,
                               info: viewModel.leftInfo,
                               coordinator: viewModel.coordinator,
                               onOpen: { viewModel.openPanel(side: .left) },
                               onDrop: { viewModel.handleDrop(side: .left, urls: $0) },
                               onCompareHash: { viewModel.compareHashWithClipboard(side: .left) })
                    .frame(minWidth: 320, idealWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
                FileColumnView(side: .right,
                               info: viewModel.rightInfo,
                               coordinator: viewModel.coordinator,
                               onOpen: { viewModel.openPanel(side: .right) },
                               onDrop: { viewModel.handleDrop(side: .right, urls: $0) },
                               onCompareHash: { viewModel.compareHashWithClipboard(side: .right) })
                    .frame(minWidth: 320, idealWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            StatusBarView(statusText: viewModel.statusText,
                          leftSpeed: viewModel.leftSpeedText,
                          rightSpeed: viewModel.rightSpeedText,
                          contextText: viewModel.contextText)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 7)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(WindowConfigurator())
        .frame(minWidth: 840, minHeight: 560)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.openPanel(side: .left)
                } label: {
                    Label("Open Left…", systemImage: "sidebar.left")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.bordered)
                .help("Open a file in the left column (⌘O)")

                Button {
                    viewModel.openPanel(side: .right)
                } label: {
                    Label("Open Right…", systemImage: "sidebar.right")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.bordered)
                .help("Open a file in the right column (⇧⌘O)")

                Button {
                    viewModel.swapSides()
                } label: {
                    Label("Swap", systemImage: "arrow.left.arrow.right")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.bordered)
                .disabled(!viewModel.canSwap)
                .help("Swap the left and right files (⇧⌘S)")

                Button {
                    viewModel.resetView()
                } label: {
                    Label("Zoom to Fit", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.bordered)
                .disabled(!viewModel.canResetView)
                .help("Zoom to Fit (⌘0)")
            }
        }
    }
}

/// Gives the hosting NSWindow the standard frame-autosave behavior so the
/// window reopens at the size and position the user left it.
private struct WindowConfigurator: NSViewRepresentable {
    final class Coordinator {
        var configured = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            configure(view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(nsView.window, coordinator: context.coordinator)
        }
    }

    private func configure(_ window: NSWindow?, coordinator: Coordinator) {
        guard let window = window, !coordinator.configured else { return }
        coordinator.configured = true
        window.setFrameAutosaveName("VisualBinaryDiffMainWindow")
        window.tabbingMode = .disallowed
    }
}

private struct FileColumnView: View {
    let side: Side
    let info: FileDisplayInfo
    let coordinator: RenderCoordinator
    let onOpen: () -> Void
    let onDrop: ([URL]) -> Void
    let onCompareHash: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            FileHeaderView(side: side,
                           info: info,
                           onOpen: onOpen,
                           onDrop: onDrop,
                           onCompareHash: onCompareHash)
            Divider()
            MetalViewRepresentable(side: side,
                                   coordinator: coordinator,
                                   onDrop: { side, urls in onDrop(urls) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct CopyButton: View {
    let value: String
    let help: String
    @State private var copied = false

    var body: some View {
        Button {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10, weight: .medium))
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(copied ? Color.accentColor : Color.secondary)
        .help(help)
    }
}

private struct FileHeaderView: View {
    let side: Side
    let info: FileDisplayInfo
    let onOpen: () -> Void
    let onDrop: ([URL]) -> Void
    let onCompareHash: () -> Void
    @State private var isTargeted = false

    private var title: String {
        side == .left ? "Left file" : "Right file"
    }

    private var subtitle: String {
        let size = Format.sizeDescription(info.size)
        if info.kind.isEmpty || info.kind == "File" {
            return size
        }
        return "\(info.kind) · \(size)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if info.id != nil {
                HStack(spacing: 5) {
                    DraggableText(display: info.name,
                                  dragValue: info.path,
                                  fontSize: 15,
                                  weight: .semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 20)
                    CopyButton(value: info.path, help: "Copy full path")
                    openButton
                }

                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 5) {
                    Text("SHA-256")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    if let hash = info.hashHex {
                        DraggableText(display: hash,
                                      dragValue: hash,
                                      fontSize: 10.5,
                                      weight: .regular,
                                      monospaced: true,
                                      onDoubleClick: onCompareHash,
                                      toolTip: "Double-click to compare with the clipboard",
                                      textColor: NSColor.secondaryLabelColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 15)
                        CopyButton(value: hash, help: "Copy SHA-256 hash")
                    } else if case .failed = info.state {
                        Text("—")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Calculating…")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 3)
            } else if let error = info.errorMessage {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 20)
                    openButton
                }
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            } else {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 20)
                    openButton
                }
                Text("Drop a file here or click Open")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 92, alignment: .topLeading)
        .background(isTargeted ? Color.accentColor.opacity(0.10) : Color.clear)
        .dropDestination(for: URL.self) { urls, _ in
            onDrop(urls)
            return !urls.isEmpty
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }

    private var openButton: some View {
        Button(action: onOpen) {
            Label("Open…", systemImage: "folder")
                .font(.system(size: 11.5, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Choose a file to open in the \(side == .left ? "left" : "right") column")
    }
}

private struct StatusBarView: View {
    let statusText: String
    let leftSpeed: String
    let rightSpeed: String
    let contextText: String

    var body: some View {
        HStack(spacing: 10) {
            Text(statusText)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(statusText)

            Spacer(minLength: 8)

            if !contextText.isEmpty {
                Text(contextText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Pointer offset and left/right byte at that offset")
            }

            if leftSpeed != "—" || rightSpeed != "—" {
                SpeedPill(label: "L", speed: leftSpeed)
                SpeedPill(label: "R", speed: rightSpeed)
            }

            Divider()
                .frame(height: 12)

            LegendSwatch(label: "Same", colors: [Color(white: 0.86), Color(white: 0.42)])
            LegendSwatch(label: "Changed", colors: [
                Color(red: 0.85, green: 0.25, blue: 0.25),
                Color(red: 0.85, green: 0.25, blue: 0.25)
            ])
            LegendSwatch(label: "Additional", colors: [
                Color(red: 0.37, green: 0.55, blue: 0.76).opacity(0.65),
                Color(red: 0.37, green: 0.55, blue: 0.76).opacity(0.65)
            ])
        }
    }
}

private struct SpeedPill: View {
    let label: String
    let speed: String

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
            Text(speed)
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 72, alignment: .leading)
        }
    }
}

private struct LegendSwatch: View {
    let label: String
    let colors: [Color]

    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                .frame(width: 9, height: 9)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }
}
