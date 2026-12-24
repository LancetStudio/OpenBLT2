#if OPENBLT2_APPSTORE
import SwiftUI

struct StoreWorkspace: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: StorePurchases
    @Environment(\.scenePhase) private var phase
    @State private var showingOffer = false

    var body: some View {
        Group {
            if store.access.allowsWork(at: Date()) {
                ContentView(state: state)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if case .trial(let end) = store.access {
                            HStack {
                                Image(systemName: "clock")
                                Text("试用至 \(end.formatted(date: .abbreviated, time: .shortened))")
                                Spacer()
                                Button("永久解锁…") { showingOffer = true }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(.bar)
                        }
                    }
                    .sheet(isPresented: $showingOffer) {
                        StoreOffer(store: store, dismiss: { showingOffer = false })
                    }
            } else {
                StoreOffer(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(minWidth: 1000, minHeight: 600)
        .onAppear { store.start() }
        .onChange(of: store.access, initial: true) { _, newValue in
            showingOffer = false
            state.accessChanged(newValue)
        }
        .onChange(of: phase) { _, value in
            if value == .active {
                if store.access != .checking { store.reconcile() }
                Task { await store.refresh() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
            if store.access != .checking { store.reconcile() }
        }
    }
}

struct StoreOffer: View {
    @ObservedObject var store: StorePurchases
    var dismiss: (() -> Void)?

    private var title: String {
        switch store.access {
        case .checking: "正在验证购买…"
        case .expired: "3 天试用已结束"
        case .revoked: "永久解锁已撤销"
        case .trial: "正在免费试用"
        case .locked: "免费试用 3 天"
        case .lifetime: "已永久解锁"
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit().frame(width: 86, height: 86)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("OpenBLT2").font(.system(size: 29, weight: .semibold))
                Text("查看 BLT2 和 16 位 TIFF，调整色标、测量 ROI 并批量导出。")
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                Text(title).font(.title2.bold())
                if store.access == .checking {
                    ProgressView().controlSize(.small)
                } else {
                    if store.access == .locked {
                        Text("确认领取后可使用全部功能 72 小时。试用结束不会自动扣费。")
                    } else if case .trial(let end) = store.access {
                        Text("试用至 \(end.formatted(date: .abbreviated, time: .shortened))，到期不会自动扣费。")
                    }
                    Text("试用到期后，打开图像、测量和导出需要永久解锁。原文件不受影响。")
                        .foregroundStyle(.secondary)
                    if let price = store.price {
                        Text("一次支付 \(price)，永久使用全部功能，无订阅。").font(.headline)
                    }
                    if store.access == .locked {
                        Button("开始 3 天免费试用") { Task { await store.buy(StoreID.trial) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(!store.canTry)
                    }
                    if let price = store.price {
                        Button("永久解锁  \(price)") { Task { await store.buy(StoreID.lifetime) } }
                            .buttonStyle(.bordered)
                    }
                    if store.loading {
                        ProgressView("正在获取 App Store 价格…").controlSize(.small)
                    } else if store.price == nil || (store.access == .locked && !store.canTry) {
                        Text("部分商品暂不可用，请检查 App Store 连接后重试。")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .controlSize(.large)
            .disabled(store.busy)
            .frame(maxWidth: .infinity)
            .padding(22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.1)))
            if let notice = store.notice { Text(notice).foregroundStyle(.secondary) }
            HStack(spacing: 24) {
                Button("恢复购买") { Task { await store.restore() } }
                Button("重新检查") {
                    store.loadCatalog()
                    Task { await store.refresh() }
                }
                if let dismiss { Button("返回工作区", action: dismiss) }
                if store.busy { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.link).disabled(store.busy)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(26)
        .frame(width: 554)
    }
}
#endif
