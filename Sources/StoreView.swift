#if OPENBLT2_APPSTORE
import SwiftUI

struct StoreWorkspace: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: StorePurchases
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let allowsWork = store.access.allowsWork(at: Date())
        Group {
            if allowsWork {
                ContentView(state: state)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if case .trial(let end) = store.access {
                            HStack {
                                Image(systemName: "clock")
                                Text(L10n.fmt("试用至 %@", L10n.formatDate(end)))
                                Spacer()
                                Button(L10n.tr("永久解锁…")) { state.presentStoreOffer() }
                                    .buttonStyle(.borderedProminent)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .disabled(state.isBusy || state.isCropping || state.isModalSheetPresented)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(.bar)
                            .overlay(alignment: .bottom) { Divider() }
                        }
                    }
                    .sheet(isPresented: $state.showingStoreOffer) {
                        StoreOffer(store: store, dismiss: { state.showingStoreOffer = false })
                    }
            } else {
                StoreOffer(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
            }
        }
        .frame(minWidth: allowsWork ? state.minimumWindowWidth : 520, minHeight: 600)
        .onAppear { store.start() }
        .onChange(of: store.access, initial: true) { _, newValue in
            state.showingStoreOffer = false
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
        case .checking: L10n.tr("正在验证购买…")
        case .expired: L10n.tr("3 天试用已结束")
        case .revoked: L10n.tr("永久解锁已撤销")
        case .trial: L10n.tr("正在免费试用")
        case .locked: L10n.tr("免费试用 3 天")
        case .lifetime: L10n.tr("已永久解锁")
        }
    }

    private var offerContent: some View {
        VStack(spacing: 20) {
            BrandHeader(subtitle: L10n.tr("查看 BLT2 和 16 位 TIFF，调整色标、测量 ROI 并批量导出。"))
            VStack(spacing: 12) {
                Text(title).font(.title2.bold())
                if store.access == .checking {
                    ProgressView().controlSize(.small)
                } else if store.access == .lifetime {
                    Text(L10n.tr("一次购买，永久使用全部功能，无订阅。"))
                        .foregroundStyle(.secondary)
                } else {
                    if store.access == .locked {
                        Text(L10n.tr("确认领取后可使用全部功能 72 小时。试用结束不会自动扣费。"))
                    } else if case .trial(let end) = store.access {
                        Text(L10n.fmt("试用至 %@，到期不会自动扣费。", L10n.formatDate(end)))
                    }
                    Text(L10n.tr("试用到期后，打开图像、测量和导出需要永久解锁。原文件不受影响。"))
                        .foregroundStyle(.secondary)
                    if store.price != nil {
                        Text(L10n.tr("一次购买，永久使用全部功能，无订阅。"))
                    }
                    VStack(spacing: 10) {
                        if store.access == .locked {
                            CapsuleAction(L10n.tr("开始 3 天免费试用"), primary: true) {
                                Task { await store.buy(StoreID.trial) }
                            }
                            .disabled(!store.canTry)
                        }
                        if let price = store.price {
                            CapsuleAction(L10n.fmt("永久解锁 · %@", price), primary: store.access != .locked) {
                                Task { await store.buy(StoreID.lifetime) }
                            }
                            .disabled(!store.canBuy)
                        }
                    }
                    .frame(maxWidth: 320)
                    if store.paymentsRestricted {
                        Text(L10n.tr("此 Mac 当前限制了 App 内购买，请在「屏幕使用时间」或设备管理设置中允许购买后重试。"))
                            .foregroundStyle(.secondary)
                    } else if store.loading {
                        ProgressView(L10n.tr("正在获取 App Store 价格…")).controlSize(.small)
                    } else if store.showsUnavailableProductsNotice {
                        Text(L10n.tr("部分商品暂不可用，请检查 App Store 连接后重试。"))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .controlSize(.large)
            .disabled(store.busy)
            .frame(maxWidth: .infinity)
            .padding(22)
            .workspaceSurface()
            if let notice = store.verificationNotice ?? store.notice { Text(notice).foregroundStyle(.secondary) }
            HStack(spacing: 20) {
                Button(L10n.tr("恢复购买")) { Task { await store.restore() } }
                    .disabled(store.busy)
                Button(L10n.tr("重新检查")) {
                    store.loadCatalog()
                    Task { await store.refresh() }
                }
                .disabled(store.busy)
                if let privacyURL = URL(string: "https://github.com/LancetStudio/OpenBLT2#privacy") {
                    Link(L10n.tr("隐私政策"), destination: privacyURL)
                }
                if let dismiss {
                    Button(L10n.tr("返回工作区"), action: dismiss).keyboardShortcut(.cancelAction)
                }
                if store.busy { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.link)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(26)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            offerContent
            ScrollView {
                offerContent
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(minWidth: 490, idealWidth: 554, maxWidth: 554)
    }
}
#endif
