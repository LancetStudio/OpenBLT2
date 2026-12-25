import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var pendingURLs: [URL] = []
    weak var sharedState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        flushPendingURLs()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            if let state = self.sharedState {
                state.openURLs(urls)
                NSApp.activate()
            } else {
                self.pendingURLs.append(contentsOf: urls)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @MainActor
    func flushPendingURLs() {
        guard let state = sharedState, !pendingURLs.isEmpty else { return }
        let urls = pendingURLs
        pendingURLs.removeAll()
        state.openURLs(urls)
    }
}

@main
struct OpenBLT2App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("OpenBLT2", id: "main") {
            Group {
                #if OPENBLT2_APPSTORE
                StoreWorkspace(state: state, store: state.store)
                #else
                ContentView(state: state)
                #endif
            }
                .onAppear {
                    appDelegate.sharedState = state
                    appDelegate.flushPendingURLs()
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1240, height: 800)
        .commands {
            #if OPENBLT2_APPSTORE
            WorkspaceCommands(state: state, store: state.store)
            #else
            WorkspaceCommands(state: state)
            #endif
        }
    }
}

private struct WorkspaceCommands: Commands {
    @ObservedObject var state: AppState
    #if OPENBLT2_APPSTORE
    @ObservedObject var store: StorePurchases
    private var hasAccess: Bool { store.access.allowsWork(at: Date()) }
    #else
    private var hasAccess: Bool { true }
    #endif

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开 .blt2 / 文件夹...") {
                state.presentOpenPanel()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!hasAccess || state.isBusy)

            Divider()

            Button("导出当前图 + 标尺...") {
                state.exportCurrentImage(includeColorbar: true)
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!hasAccess || state.isBusy || state.activeSample == nil ||
                state.currentImageSettings.displayMode == .brightfield)

            Button("批量导出已选小鼠...") {
                state.showBatchOptions()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!hasAccess || state.isBusy || state.selectedSamples.isEmpty)
        }
    }
}
