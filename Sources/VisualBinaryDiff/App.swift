import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct VisualBinaryDiffApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = ViewModel()

    var body: some Scene {
        WindowGroup("Visual Binary Diff") {
            ContentView(viewModel: viewModel)
        }
        .defaultSize(width: 1160, height: 840)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Left…") {
                    viewModel.openPanel(side: .left)
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Open Right…") {
                    viewModel.openPanel(side: .right)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Swap Sides") {
                    viewModel.swapSides()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!viewModel.canSwap)
            }

            CommandMenu("View") {
                Button("Zoom In") {
                    viewModel.zoomIn()
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(!viewModel.hasFiles)

                Button("Zoom Out") {
                    viewModel.zoomOut()
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!viewModel.canResetView)

                Divider()

                Button("Zoom to Fit") {
                    viewModel.resetView()
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!viewModel.canResetView)
            }
        }
    }
}
