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
                for window in NSApp.windows where window.canBecomeMain {
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                }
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

/// Tracks when an AppKit text field editor holds focus so Cmd+Z / Shift+Cmd+Z natively undo typing
/// instead of unexpectedly triggering workspace-level undo/redo.
@MainActor
final class TextUndoObserver: ObservableObject {
    @Published private(set) var isEditingText = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private var isRefreshing = false
    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        // Never subscribe to NSUndoManagerCheckpoint: querying undoManager.canRedo posts a checkpoint
        // notification itself, which would trigger an infinite MainActor feedback loop.
        let names: [Notification.Name] = [
            NSText.didBeginEditingNotification,
            NSText.didChangeNotification,
            NSText.didEndEditingNotification,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSMenu.didBeginTrackingNotification,
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            tokens.append(token)
        }
    }

    deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let nextEditing: Bool
        let nextCanUndo: Bool
        let nextCanRedo: Bool
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.isEditable {
            nextEditing = true
            nextCanUndo = textView.undoManager?.canUndo ?? false
            nextCanRedo = textView.undoManager?.canRedo ?? false
        } else {
            nextEditing = false
            nextCanUndo = false
            nextCanRedo = false
        }
        if isEditingText != nextEditing { isEditingText = nextEditing }
        if canUndo != nextCanUndo { canUndo = nextCanUndo }
        if canRedo != nextCanRedo { canRedo = nextCanRedo }
    }

    func undoText() {
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.isEditable {
            textView.undoManager?.undo()
        }
        refresh()
    }

    func redoText() {
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.isEditable {
            textView.undoManager?.redo()
        }
        refresh()
    }
}

@main
struct OpenBLT2App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState()
    @StateObject private var textUndo = TextUndoObserver()

    private var errorAlertPresented: Binding<Bool> {
        Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } }
        )
    }

    var body: some Scene {
        Window("OpenBLT2", id: "main") {
            Group {
                #if OPENBLT2_APPSTORE
                StoreWorkspace(state: state, store: state.store)
                #else
                ContentView(state: state)
                #endif
            }
            .alert(state.alertTitle, isPresented: errorAlertPresented) {
                Button(L10n.tr("确定"), role: .cancel) { state.errorMessage = nil }
            } message: {
                Text(state.errorMessage ?? "")
            }
            .environment(\.locale, state.effectiveLocale)
            .id(state.appLanguage)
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
            WorkspaceCommands(state: state, textUndo: textUndo, store: state.store)
            #else
            WorkspaceCommands(state: state, textUndo: textUndo)
            #endif
        }
    }
}

private struct WorkspaceCommands: Commands {
    @ObservedObject var state: AppState
    @ObservedObject var textUndo: TextUndoObserver
    #if OPENBLT2_APPSTORE
    @ObservedObject var store: StorePurchases
    private var hasAccess: Bool { store.access.allowsWork(at: Date()) }
    #else
    private var hasAccess: Bool { true }
    #endif

    private var hasModalSheet: Bool {
        state.isModalSheetPresented
    }

    private var canAct: Bool {
        hasAccess && !state.isBusy && !state.isCropping && !hasModalSheet
    }
    private var languageSwitchDisabled: Bool {
        state.isBusy || state.isCropping || hasModalSheet
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Divider()
            #if OPENBLT2_APPSTORE
            Button(L10n.tr("管理购买 / 恢复购买…")) {
                state.presentStoreOffer()
            }
            .disabled(!canAct)
            #endif
            Button(L10n.tr("隐私政策…")) {
                if let url = URL(string: "https://github.com/LancetStudio/OpenBLT2#privacy") {
                    NSWorkspace.shared.open(url)
                }
            }
        }

        CommandGroup(replacing: .newItem) {
            Button(L10n.tr("打开样本或文件夹…")) {
                state.presentOpenPanel()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!canAct)

            Divider()

            let fmt = state.exportImageFormat.rawValue
            let hasBF = state.activeSample?.brightfield != nil

            Picker(L10n.tr("导出格式（300 DPI）"), selection: $state.exportImageFormat) {
                ForEach(ExportImageFormat.allCases) { format in
                    Text(format.rawValue).tag(format)
                }
            }
            .disabled(!canAct)

            Button(
                hasBF
                    ? L10n.fmt("导出组合图（明场 + 发光 + 标尺 · %@）…", fmt)
                    : L10n.fmt("导出组合图（发光 + 标尺 · %@）…", fmt)
            ) {
                state.exportCompositeWithScale()
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!canAct || state.activeSample == nil)

            Menu(L10n.fmt("单独导出图层（%@）", fmt)) {
                Button(L10n.tr("明场图…")) { state.exportSampleLayer(.brightfield) }
                    .disabled(state.activeSample?.brightfield == nil)
                Button(L10n.tr("发光图…")) { state.exportSampleLayer(.luminescence) }
                Button(L10n.tr("透明发光层…")) { state.exportSampleLayer(.cutout) }
                Button(L10n.tr("明场叠加图（不含标尺）…")) { state.exportSampleLayer(.overlay) }
                    .disabled(state.activeSample?.brightfield == nil)
                Divider()
                Button(L10n.tr("独立标尺…")) { state.exportStandaloneColorbar() }
            }
            .disabled(!canAct || state.activeSample == nil)

            Button(L10n.fmt("导出拼图（%@）…", fmt)) {
                state.exportFigureGridNow()
            }
            .disabled(!canAct || state.selectedSamples.isEmpty || !state.effectiveUseUnifiedScale ||
                (state.displayMode.requiresBrightfield && !state.selectionHasBrightfield))

            Button(L10n.tr("导出 16 位原始 TIFF…")) {
                state.exportCurrentRaw16TIFF()
            }
            .disabled(!canAct || state.activeSample == nil)

            Button(L10n.tr("批量导出已选样本…")) {
                state.showBatchOptions()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!canAct || state.selectedSamples.isEmpty)
        }

        CommandGroup(replacing: .undoRedo) {
            if textUndo.isEditingText {
                Button(L10n.tr("撤销键入")) {
                    textUndo.undoText()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!textUndo.canUndo)

                Button(L10n.tr("重做键入")) {
                    textUndo.redoText()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!textUndo.canRedo)
            } else {
                Button(state.undoActionName.map { L10n.fmt("撤销：%@", $0) } ?? L10n.tr("撤销")) {
                    state.undo()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!canAct || !state.canUndo)

                Button(state.redoActionName.map { L10n.fmt("重做：%@", $0) } ?? L10n.tr("重做")) {
                    state.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!canAct || !state.canRedo)
            }
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L10n.tr("复制当前样本 ROI")) {
                state.copyROICSVToClipboard()
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!canAct || state.activeROIStats == nil)

            Button(L10n.tr("复制勾选样本 ROI")) {
                state.copyROICSVToClipboard(selected: true)
            }
            .disabled(!canAct || !state.selectionHasAnyValidROI)

            Button(L10n.tr("用当前样本的 ROI 替换共用 ROI")) {
                state.replaceSharedROIWithActive()
            }
            .disabled(!canAct || !state.canReplaceSharedROI)

            Button(L10n.tr("清除当前 ROI")) {
                state.setActiveROI(nil)
            }
            .disabled(!canAct || state.activeROI == nil)

            Divider()

            Button(state.selectedSampleIDs.count == state.samples.count ? L10n.tr("取消全选样本") : L10n.tr("全选样本")) {
                state.toggleSelectAll()
            }
            .disabled(!canAct || state.samples.isEmpty)

            Button(L10n.tr("样本上移一位")) {
                if let id = state.activeSample?.id { state.moveSample(id, delta: -1) }
            }
            .keyboardShortcut(.upArrow, modifiers: [.option, .command])
            .disabled(!canAct || state.activeSample.map { !state.canMoveSample($0.id, delta: -1) } ?? true)

            Button(L10n.tr("样本下移一位")) {
                if let id = state.activeSample?.id { state.moveSample(id, delta: 1) }
            }
            .keyboardShortcut(.downArrow, modifiers: [.option, .command])
            .disabled(!canAct || state.activeSample.map { !state.canMoveSample($0.id, delta: 1) } ?? true)

            Button(L10n.tr("按名称排序样本")) {
                state.sortSamplesByName()
            }
            .disabled(!canAct || state.samples.count < 2)

            Button(L10n.tr("按峰值排序样本")) {
                state.sortSamplesByPeak()
            }
            .disabled(!canAct || state.samples.count < 2)

            Button(L10n.tr("反转样本顺序")) {
                state.reverseSamplesOrder()
            }
            .disabled(!canAct || state.samples.count < 2)

            Divider()

            Button(L10n.tr("从列表移除当前样本")) {
                if let id = state.activeSample?.id { state.removeSample(id) }
            }
            .disabled(!canAct || state.activeSample == nil)
        }

        CommandGroup(after: .sidebar) {
            Divider()
            Button(state.sidebarVisible ? L10n.tr("隐藏样本列表") : L10n.tr("显示样本列表")) {
                state.sidebarVisible.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(!canAct || state.samples.isEmpty)

            Button(state.inspectorVisible ? L10n.tr("隐藏检查器") : L10n.tr("显示检查器")) {
                state.inspectorVisible.toggle()
            }
            .keyboardShortcut("i", modifiers: [.option, .command])
            .disabled(!canAct || state.samples.isEmpty)

            Divider()

            Button(L10n.tr("单图视图")) {
                state.viewMode = .single
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(!canAct || state.samples.isEmpty)

            Button(L10n.tr("拼图视图")) {
                state.viewMode = .grid
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(!canAct || state.samples.isEmpty)

            Divider()

            Button(L10n.tr("放大")) {
                state.zoomIn()
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(!canAct || state.viewMode != .single || state.activeSample == nil || state.zoomScale >= 4)

            Button(L10n.tr("缩小")) {
                state.zoomOut()
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(!canAct || state.viewMode != .single || state.activeSample == nil || state.zoomScale <= 0.5)

            Button(L10n.tr("适应窗口")) {
                state.resetZoom()
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(!canAct || state.viewMode != .single || state.activeSample == nil)

            Divider()

            Picker(L10n.tr("界面语言"), selection: Binding(
                get: { state.appLanguage },
                set: { state.setAppLanguage($0) }
            )) {
                ForEach(AppLanguage.allCases) { lang in
                    Text(lang.menuTitle).tag(lang)
                }
            }
            .disabled(languageSwitchDisabled)
        }

        CommandMenu(L10n.tr("图像")) {
            Picker(L10n.tr("显示模式"), selection: $state.displayMode) {
                ForEach(DisplayMode.allCases) { mode in
                    Text(mode.localizedTitle).tag(mode)
                        .disabled(mode.requiresBrightfield && !state.canDisplayBrightfield)
                }
            }
            .disabled(!canAct || state.samples.isEmpty)

            Toggle(L10n.tr("对数标尺 (Log₁₀)"), isOn: Binding(
                get: { state.settings.useLogScale },
                set: { log in
                    var s = state.settings
                    s.useLogScale = log
                    if log { s.scaleMin = max(1, s.scaleMin) }
                    s.sanitize()
                    state.settings = s
                }
            ))
            .disabled(!canAct || state.samples.isEmpty)

            Divider()

            Button(L10n.tr("ROI 定量测量…")) {
                state.openROIMeasurement()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!canAct || state.activeSample == nil)

            Button(L10n.tr("调整裁切…")) {
                state.beginCrop()
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(!canAct || state.activeSample == nil)

            Button(L10n.tr("居中裁黑边")) {
                state.setCrop(.centered)
            }
            .disabled(!hasAccess || state.isBusy || hasModalSheet || state.activeSample == nil)

            Button(L10n.tr("重置裁切")) {
                state.setCrop(.full)
            }
            .disabled(!hasAccess || state.isBusy || hasModalSheet || state.activeSample == nil)

            Divider()

            Button(L10n.tr("自动发光范围（组原生范围）")) {
                state.applyAutoGroupRange()
            }
            .disabled(!canAct || state.samples.isEmpty)

            Button(L10n.tr("重置明场调整")) {
                state.resetBrightfield()
            }
            .disabled(!canAct || state.samples.isEmpty)
        }
    }
}
