import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VBDCore

private let windowBackground = Color(red: 236.0 / 255.0, green: 236.0 / 255.0, blue: 240.0 / 255.0)
private let columnSpacing: CGFloat = 12
private let horizontalPadding: CGFloat = 14

extension FileDisplayInfo {
    var borderColor: Color {
        if errorMessage != nil {
            return Color(red: 0.82, green: 0.15, blue: 0.15)
        }
        guard let state = state else {
            return Color(white: 0.78)
        }
        switch state {
        case .reading:
            return Color(white: 0.60)
        case .complete:
            return Color.black
        case .failed:
            return Color(red: 0.82, green: 0.15, blue: 0.15)
        }
    }
}

struct ContentView: View {
    @StateObject private var viewModel = ViewModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: columnSpacing) {
                FileHeaderView(side: .left,
                               info: viewModel.leftInfo,
                               onOpen: { viewModel.openPanel(side: .left) },
                               onDrop: { viewModel.handleDrop(side: .left, urls: $0) },
                               onCompareHash: { viewModel.compareHashWithClipboard(side: .left) })
                FileHeaderView(side: .right,
                               info: viewModel.rightInfo,
                               onOpen: { viewModel.openPanel(side: .right) },
                               onDrop: { viewModel.handleDrop(side: .right, urls: $0) },
                               onCompareHash: { viewModel.compareHashWithClipboard(side: .right) })
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, 14)
            .padding(.bottom, 10)

            ZStack {
                MetalViewRepresentable(coordinator: viewModel.coordinator,
                                       onDrop: { side, urls in viewModel.handleDrop(side: side, urls: urls) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: columnSpacing) {
                    PaneBorderView(color: viewModel.leftInfo.borderColor)
                    PaneBorderView(color: viewModel.rightInfo.borderColor)
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, horizontalPadding)

            StatusBarView(statusText: viewModel.statusText,
                          leftSpeed: viewModel.leftSpeedText,
                          rightSpeed: viewModel.rightSpeedText)
                .padding(.horizontal, horizontalPadding + 2)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.82))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.black.opacity(0.07))
                        .frame(height: 1)
                }
        }
        .background(windowBackground)
        .preferredColorScheme(.light)
        .frame(minWidth: 840, minHeight: 560)
    }
}

private struct PaneBorderView: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(color, lineWidth: 1.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private var strokeColor: Color {
        isTargeted ? Color.accentColor : info.borderColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if info.id != nil {
                    DraggableText(display: info.name,
                                  dragValue: info.path,
                                  fontSize: 14.5,
                                  weight: .semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 20)
                    CopyButton(value: info.path, help: "Copy full path")
                } else {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(info.errorMessage == nil ? Color.secondary : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button(action: onOpen) {
                    Label("Open…", systemImage: "folder")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Choose a file to open in the \(side == .left ? "left" : "right") column")
            }

            if info.id == nil {
                if let error = info.errorMessage {
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(red: 0.78, green: 0.12, blue: 0.12))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                } else {
                    Text("Drop a file here or click Open")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
            } else {
                HStack(spacing: 5) {
                    Text("SHA-256")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    if let hash = info.hashHex {
                        DraggableText(display: hash,
                                      dragValue: hash,
                                      fontSize: 11,
                                      weight: .regular,
                                      monospaced: true,
                                      onDoubleClick: onCompareHash,
                                      toolTip: "Double-click to compare with the clipboard")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 15)
                        CopyButton(value: hash, help: "Copy SHA-256 hash")
                    } else if case .failed = info.state {
                        Text("—")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Calculating…")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)

                Text(Format.sizeDescription(info.size))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 98, alignment: .topLeading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: 1.5)
        }
        .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: 1)
        .dropDestination(for: URL.self) { urls, _ in
            onDrop(urls)
            return !urls.isEmpty
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }
}

private struct StatusBarView: View {
    let statusText: String
    let leftSpeed: String
    let rightSpeed: String

    var body: some View {
        HStack(spacing: 14) {
            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(white: 0.16))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(statusText)
            Spacer(minLength: 12)
            SpeedPill(label: "L", speed: leftSpeed)
            SpeedPill(label: "R", speed: rightSpeed)
        }
    }
}

private struct SpeedPill: View {
    let label: String
    let speed: String

    var body: some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 17, height: 16)
                .background(Color.black.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(speed)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(white: 0.25))
                .frame(minWidth: 82, alignment: .leading)
        }
    }
}
