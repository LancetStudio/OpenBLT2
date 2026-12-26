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

    private var canAct: Bool { hasAccess && !state.isBusy && !state.isCropping }

    var body: some Commands {
        #if OPENBLT2_APPSTORE
        CommandGroup(after: .appInfo) {
            Divider()
            Button("管理购买 / 恢复购买…") {
                state.showingStoreOffer = true
            }
            .disabled(!hasAccess || state.isBusy)
        }
        #endif

        CommandGroup(replacing: .newItem) {
            Button("打开样本或文件夹…") {
                state.presentOpenPanel()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!canAct)

            Divider()

            let fmt = state.exportImageFormat.rawValue
            let hasBF = state.activeSample?.brightfield != nil

            Picker("导出格式（300 DPI）", selection: $state.exportImageFormat) {
                ForEach(ExportImageFormat.allCases) { format in
                    Text(format.rawValue).tag(format)
                }
            }
            .disabled(!canAct)

            Button(hasBF ? "导出组合图（三合一 · \(fmt)）…" : "导出组合图（发光 + 标尺 · \(fmt)）…") {
                state.exportCompositeWithScale()
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!canAct || state.activeSample == nil)

            Menu("单独导出图层（\(fmt)）") {
                Button("明场图…") { state.exportSampleLayer(.brightfield) }
                    .disabled(state.activeSample?.brightfield == nil)
                Button("发光图…") { state.exportSampleLayer(.luminescence) }
                Button("透明发光层…") { state.exportSampleLayer(.cutout) }
                Button("明场叠加图（不含标尺）…") { state.exportSampleLayer(.overlay) }
                    .disabled(state.activeSample?.brightfield == nil)
                Divider()
                Button("独立标尺…") { state.exportStandaloneColorbar() }
            }
            .disabled(!canAct || state.activeSample == nil)

            Button("导出拼图（\(fmt)）…") {
                state.exportFigureGridNow()
            }
            .disabled(!canAct || state.selectedSamples.isEmpty || !state.effectiveUseUnifiedScale ||
                (state.displayMode.requiresBrightfield && !state.selectionHasBrightfield))

            Button("导出 16 位原始 TIFF…") {
                state.exportCurrentRaw16TIFF()
            }
            .disabled(!canAct || state.activeSample == nil)

            Button("批量导出已选样本…") {
                state.showBatchOptions()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!canAct || state.selectedSamples.isEmpty)
        }

        CommandGroup(replacing: .undoRedo) {
            Button(state.undoActionName.map { "撤销\($0)" } ?? "撤销") {
                state.undo()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!canAct || !state.canUndo)

            Button(state.redoActionName.map { "重做\($0)" } ?? "重做") {
                state.redo()
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!canAct || !state.canRedo)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("复制当前样本 ROI") {
                state.copyROICSVToClipboard()
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!canAct || state.activeROI == nil)

            Button("复制勾选样本 ROI") {
                state.copyROICSVToClipboard(selected: true)
            }
            .disabled(!canAct || state.selectedSamples.isEmpty)

            Button("用当前样本的 ROI 替换共用 ROI") {
                state.replaceSharedROIWithActive()
            }
            .disabled(!canAct || !state.canReplaceSharedROI)

            Button("清除当前 ROI") {
                state.setActiveROI(nil)
            }
            .disabled(!canAct || state.activeROI == nil)

            Divider()

            Button("样本上移一位") {
                if let id = state.activeSample?.id { state.moveSample(id, delta: -1) }
            }
            .keyboardShortcut(.upArrow, modifiers: [.option, .command])
            .disabled(!canAct || state.activeSample.map { !state.canMoveSample($0.id, delta: -1) } ?? true)

            Button("样本下移一位") {
                if let id = state.activeSample?.id { state.moveSample(id, delta: 1) }
            }
            .keyboardShortcut(.downArrow, modifiers: [.option, .command])
            .disabled(!canAct || state.activeSample.map { !state.canMoveSample($0.id, delta: 1) } ?? true)

            Button("按名称排序样本") {
                state.sortSamplesByName()
            }
            .disabled(!canAct || state.samples.count < 2)
        }

        CommandGroup(after: .sidebar) {
            Divider()
            Button(state.sidebarVisible ? "隐藏样本列表" : "显示样本列表") {
                state.sidebarVisible.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(!hasAccess || state.samples.isEmpty || state.isCropping)

            Button(state.inspectorVisible ? "隐藏检查器" : "显示检查器") {
                state.inspectorVisible.toggle()
            }
            .keyboardShortcut("i", modifiers: [.option, .command])
            .disabled(!hasAccess || state.samples.isEmpty || state.isCropping)

            Divider()

            Button("单图视图") {
                state.viewMode = .single
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(!canAct || state.samples.isEmpty)

            Button("拼图视图") {
                state.viewMode = .grid
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(!canAct || state.samples.isEmpty)

            Divider()

            Button("放大") {
                state.zoomIn()
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(!canAct || state.viewMode != .single || state.activeSample == nil || state.zoomScale >= 4)

            Button("缩小") {
                state.zoomOut()
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(!canAct || state.viewMode != .single || state.activeSample == nil || state.zoomScale <= 0.5)

            Button("适应窗口") {
                state.resetZoom()
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(!canAct || state.viewMode != .single || state.activeSample == nil)
        }

        CommandMenu("图像") {
            Button("ROI 定量测量…") {
                state.openROIMeasurement()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!canAct || state.activeSample == nil)

            Button("调整裁切…") {
                state.beginCrop()
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(!canAct || state.activeSample == nil)

            Button("居中裁黑边") {
                state.setCrop(.centered)
            }
            .disabled(!hasAccess || state.isBusy || state.activeSample == nil)

            Button("重置裁切") {
                state.setCrop(.full)
            }
            .disabled(!hasAccess || state.isBusy || state.activeSample == nil)

            Divider()

            Button("自动发光范围（组原生范围）") {
                state.applyAutoGroupRange()
            }
            .disabled(!canAct || state.samples.isEmpty)

            Button("重置明场调整") {
                state.resetBrightfield()
            }
            .disabled(!canAct || state.samples.isEmpty)
        }
    }
}
