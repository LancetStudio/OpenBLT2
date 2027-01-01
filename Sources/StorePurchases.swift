#if OPENBLT2_APPSTORE
import Foundation
import Security
import StoreKit

/// Never combine a TestFlight receipt with a production purchase or another account.
struct StoreOwner: Hashable, Codable {
    let environment: String
    let account: String

    enum LoadResult {
        case found(StoreRecord)
        case notFound
        case failed(OSStatus)
    }

    func accepts(_ other: StoreOwner) -> Bool {
        guard environment == other.environment else { return false }
        if account == other.account { return true }
        // Only a concrete authenticated owner may absorb an anonymous legacy transaction from the same
        // live verified StoreKit snapshot. Never let an anonymous cached owner accept a concrete account
        // and merge historical anonymous state into it.
        return !account.isEmpty && other.account.isEmpty
    }

    // A random per-installation key keeps stale grants inaccessible on reinstall.
    // StoreKit restores the original transaction (including its original trial date).
    private var marker: URL {
        URL.applicationSupportDirectory.appending(path: "OpenBLT2-Store-\(environment)")
    }

    struct LastOwnerState: Codable, Equatable {
        let account: String
        let rejected: Bool
    }

    /// Infer the expected distribution environment for offline cold-launch Keychain lookup.
    /// Production MAS builds (no embedded provisioning profile or sandbox receipt) never read Sandbox/Xcode grants.
    static func offlineFallbackEnvironment() -> String? {
        StoreEnvironmentResolver.offlineFallbackEnvironment()
    }

    private static var legacyLastOwnerPointerURL: URL {
        URL.applicationSupportDirectory.appending(path: "OpenBLT2-Store-LastOwner.json")
    }

    private static func installationID(for environment: String, create: Bool) throws -> UUID {
        let markerURL = URL.applicationSupportDirectory.appending(path: "OpenBLT2-Store-\(environment)")
        if let data = try? Data(contentsOf: markerURL),
           let value = UUID(uuidString: String(decoding: data, as: UTF8.self)) {
            return value
        }
        guard create else { throw CocoaError(.fileNoSuchFile) }
        let installation = UUID()
        try FileManager.default.createDirectory(
            at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(installation.uuidString.utf8).write(to: markerURL, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = markerURL
        try? file.setResourceValues(values)
        return installation
    }

    private static func lastStateQuery(for environment: String, create: Bool) throws -> [String: Any] {
        let installation = try installationID(for: environment, create: create)
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: StoreID.bundle + ".access.v1",
            kSecAttrAccount as String: "last-owner:\(environment):\(installation.uuidString)",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    @discardableResult
    static func saveLastState(_ state: LastOwnerState, for environment: String) -> Bool {
        try? FileManager.default.removeItem(at: legacyLastOwnerPointerURL)
        guard StoreID.environments.contains(environment),
              let q = try? lastStateQuery(for: environment, create: true),
              let data = try? JSONEncoder().encode(state)
        else { return false }
        let attrs = [kSecValueData as String: data] as [String: Any]
        let status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var insert = q
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    /// Deletes the protected last-owner pointer; if Keychain deletion fails, removes the installation marker
    /// so stale offline grants become inaccessible on cold launch.
    @discardableResult
    static func clearLastState(for environment: String) -> Bool {
        try? FileManager.default.removeItem(at: legacyLastOwnerPointerURL)
        var cleared = true
        if let q = try? lastStateQuery(for: environment, create: false) {
            let status = SecItemDelete(q as CFDictionary)
            cleared = (status == errSecSuccess || status == errSecItemNotFound)
        }
        if !cleared {
            let markerURL = URL.applicationSupportDirectory.appending(path: "OpenBLT2-Store-\(environment)")
            if FileManager.default.fileExists(atPath: markerURL.path) {
                do {
                    try FileManager.default.removeItem(at: markerURL)
                    cleared = true
                } catch {
                    cleared = false
                }
            }
        }
        return cleared
    }

    static func loadLastValidated(for environment: String? = offlineFallbackEnvironment()) -> (StoreOwner, StoreRecord)? {
        try? FileManager.default.removeItem(at: legacyLastOwnerPointerURL)
        guard let environment, StoreID.environments.contains(environment),
              var q = try? lastStateQuery(for: environment, create: false)
        else { return nil }
        q[kSecReturnData as String] = true
        var data: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &data)
        guard status == errSecSuccess, let bytes = data as? Data,
              let state = try? JSONDecoder().decode(LastOwnerState.self, from: bytes),
              !state.rejected
        else { return nil }
        let owner = StoreOwner(environment: environment, account: state.account)
        if case .found(let record) = owner.loadResult() {
            return (owner, record)
        }
        return nil
    }

    @discardableResult
    func rememberAsLastValidated() -> Bool {
        Self.saveLastState(LastOwnerState(account: account, rejected: false), for: environment)
    }

    private func query(create: Bool) throws -> [String: Any] {
        let installation = try Self.installationID(for: environment, create: create)
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: StoreID.bundle + ".access.v1",
            kSecAttrAccount as String: "\(environment):\(installation.uuidString):\(account)",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    func loadResult() -> LoadResult {
        guard var q = try? query(create: false) else { return .notFound }
        q[kSecReturnData as String] = true
        var data: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &data)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess, let bytes = data as? Data else {
            return .failed(status)
        }
        guard let decoded = try? JSONDecoder().decode(StoreRecord.self, from: bytes) else {
            return .failed(errSecDecode)
        }
        return .found(decoded)
    }

    func load() -> StoreRecord? {
        if case .found(let record) = loadResult() { return record }
        return nil
    }

    func save(_ record: StoreRecord) -> Bool {
        guard let q = try? query(create: true), let data = try? JSONEncoder().encode(record) else { return false }
        let attrs = [kSecValueData as String: data] as [String: Any]
        let status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess {
            rememberAsLastValidated()
            return true
        }
        guard status == errSecItemNotFound else { return false }
        var insert = q
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(insert as CFDictionary, nil) == errSecSuccess {
            rememberAsLastValidated()
            return true
        }
        return false
    }

    @discardableResult
    func invalidate() -> Bool {
        let old = try? query(create: false)
        let oldLastState = try? Self.lastStateQuery(for: environment, create: false)
        var markerRemoved = true
        if FileManager.default.fileExists(atPath: marker.path) {
            do {
                try FileManager.default.removeItem(at: marker)
            } catch {
                markerRemoved = false
            }
        }
        try? FileManager.default.removeItem(at: Self.legacyLastOwnerPointerURL)
        var keychainCleared = true
        if let old {
            let status = SecItemDelete(old as CFDictionary)
            keychainCleared = (status == errSecSuccess || status == errSecItemNotFound)
        }
        if let oldLastState {
            let status = SecItemDelete(oldLastState as CFDictionary)
            keychainCleared = keychainCleared && (status == errSecSuccess || status == errSecItemNotFound)
        }
        return markerRemoved && keychainCleared
    }
}

enum StoreNoticeMessage: Equatable, Sendable {
    case invalidBundleID
    case storeTimeout
    case appReceiptVerificationFailed
    case reconnectToVerifyReceipt
    case accountChanged
    case transactionAccountMismatch
    case transactionNotActiveYet
    case cacheCleanupFailed
    case lastStateSaveFailed
    case transactionVerificationFailed
    case purchasePending
    case transactionIncomplete
    case purchaseFailed
    case restoreNotFound
    case restoreTrialExpired
    case restoreRevoked
    case restoreFailed

    var localizedText: String {
        switch self {
        case .invalidBundleID: L10n.tr("应用标识不正确，无法验证购买。")
        case .storeTimeout: L10n.tr("暂时无法连接 App Store，请重新检查或恢复购买。")
        case .appReceiptVerificationFailed: L10n.tr("未能验证 App Store 凭证，请重试或恢复购买。")
        case .reconnectToVerifyReceipt: L10n.tr("请联网重新验证 App Store 凭证后恢复购买。")
        case .accountChanged: L10n.tr("账户发生了变化，请重新检查购买。")
        case .transactionAccountMismatch: L10n.tr("交易与当前商店账户不匹配，请确认账户后恢复购买。")
        case .transactionNotActiveYet: L10n.tr("交易尚未生效，请重新检查购买。")
        case .cacheCleanupFailed: L10n.tr("本地购买缓存清理失败，请重启应用后重新检查购买。")
        case .lastStateSaveFailed: L10n.tr("本地购买状态保存失败，如离线启动受限请恢复购买。")
        case .transactionVerificationFailed: L10n.tr("未能验证交易，请恢复购买。")
        case .purchasePending: L10n.tr("正在等待 Apple 确认，批准后将自动解锁。")
        case .transactionIncomplete: L10n.tr("交易尚未完成，请稍后恢复购买。")
        case .purchaseFailed: L10n.tr("购买未完成，请检查 App Store 连接后重试。")
        case .restoreNotFound: L10n.tr("未找到有效购买，请确认使用了原购买账户。")
        case .restoreTrialExpired: L10n.tr("未找到永久解锁记录，当前 3 天试用已结束。")
        case .restoreRevoked: L10n.tr("永久解锁记录已被撤销，如需继续使用请重新购买。")
        case .restoreFailed: L10n.tr("恢复购买未完成，请检查 App Store 账户后重试。")
        }
    }
}

@MainActor
final class StorePurchases: ObservableObject {
    @Published private(set) var access = StoreAccess.checking
    @Published private(set) var products = [String: Product]()
    @Published private(set) var busy = false
    @Published private(set) var noticeMessage: StoreNoticeMessage?
    @Published private(set) var verificationNoticeMessage: StoreNoticeMessage?
    @Published private(set) var loading = false
    @Published private(set) var appRejected = false

    var notice: String? { noticeMessage?.localizedText }
    var verificationNotice: String? { verificationNoticeMessage?.localizedText }

    private var owner: StoreOwner?
    private var ownerLoadFailed = false
    private var record = StoreRecord()
    private var started = false
    private var revision = 0
    // A foreground refresh may supersede the refresh started by a purchase.
    // Only the winning snapshot consumes these already verified notifications.
    private var pendingTransactions: [String: Transaction] = [:]
    private var finishedTransactionKeys: Set<String> = []
    private var catalogRevision = 0
    private var expiryTimer: Task<Void, Never>?
    private var lastSave = Date.distantPast

    private static func transactionRevisionKey(_ tx: Transaction) -> String {
        let rev = tx.revocationDate?.timeIntervalSinceReferenceDate.bitPattern ?? 0
        return "\(tx.id)|\(tx.signedDate.timeIntervalSinceReferenceDate.bitPattern)|\(rev)"
    }

    private static func isAppTransactionRevoked(_ proof: AppTransaction) -> Bool {
        #if compiler(>=6.4)
        if proof.revocationDate != nil { return true }
        #endif
        if let json = try? JSONSerialization.jsonObject(with: proof.jsonRepresentation) as? [String: Any],
           let raw = json["appRevocationDate"], !(raw is NSNull) {
            if let s = raw as? String { return !s.isEmpty }
            return true
        }
        return false
    }

    var price: String? { products[StoreID.lifetime]?.displayPrice }
    var hasLifetimeProduct: Bool { price != nil }
    var hasTrialProduct: Bool { products[StoreID.trial]?.price == 0 }
    var paymentsRestricted: Bool { !AppStore.canMakePayments }
    var canBuy: Bool { !paymentsRestricted && !appRejected && access != .checking && access != .lifetime && hasLifetimeProduct }
    var canTry: Bool {
        !paymentsRestricted && !appRejected && access == .locked && hasTrialProduct && hasLifetimeProduct
    }
    var showsUnavailableProductsNotice: Bool {
        access.showsUnavailableProductsNotice(
            paymentsRestricted: paymentsRestricted,
            loading: loading,
            appRejected: appRejected,
            hasVerificationNotice: verificationNoticeMessage != nil,
            hasLifetimeProduct: hasLifetimeProduct,
            hasTrialProduct: hasTrialProduct
        )
    }

    func start() {
        guard !started else { return }
        started = true
        guard Bundle.main.bundleIdentifier == StoreID.bundle else {
            access = .locked
            noticeMessage = .invalidBundleID
            return
        }
        Task {
            for await update in Transaction.updates { await receive(update) }
        }
        Task {
            for await _ in Storefront.updates {
                products = [:]
                loadCatalog()
                await refresh()
            }
        }
        Task {
            await refresh()
            for await result in Transaction.unfinished { await receive(result) }
        }
        loadCatalog()
    }

    func loadCatalog() {
        catalogRevision += 1
        let token = catalogRevision
        loading = true
        Task {
            do {
                let items = try await Product.products(for: StoreID.products)
                guard token == catalogRevision else { return }
                products = Dictionary(uniqueKeysWithValues: items.filter {
                    $0.type == .nonConsumable && ($0.id == StoreID.trial ? $0.price == 0 : $0.price > 0)
                }.map { ($0.id, $0) })
            } catch {
                guard token == catalogRevision else { return }
                products = [:]
            }
            loading = false
        }
        Task {
            try? await Task.sleep(for: .seconds(12))
            guard token == catalogRevision else { return }
            loading = false
        }
    }

    // StoreKit supplies signed local transaction history even when offline.
    // Also read latest to catch refunds which are absent from currentEntitlements.
    func refresh() async {
        guard Bundle.main.bundleIdentifier == StoreID.bundle else { return }
        revision += 1
        let token = revision
        if access == .checking {
            Task {
                try? await Task.sleep(for: .seconds(12))
                guard revision == token, access == .checking else { return }
                if owner == nil && !appRejected,
                   let (cachedOwner, cachedRecord) = StoreOwner.loadLastValidated() {
                    owner = cachedOwner
                    ownerLoadFailed = false
                    record = cachedRecord
                    lastSave = Date()
                    reconcile(forceSave: false)
                    if access.allowsWork(at: Date()) { return }
                }
                verificationNoticeMessage = .storeTimeout
                if access == .checking { access = .locked }
            }
        }
        let app = try? await AppTransaction.shared
        guard token == revision else { return }
        var verifiedOwner: StoreOwner?
        if let app {
            guard case .verified(let proof) = app,
                  proof.bundleID == StoreID.bundle, !Self.isAppTransactionRevoked(proof),
                  StoreID.environments.contains(proof.environment.rawValue) else {
                rejectApp(.appReceiptVerificationFailed)
                return
            }
            verifiedOwner = StoreOwner(environment: proof.environment.rawValue, account: proof.appTransactionID)
        } else if appRejected {
            rejectApp(.reconnectToVerifyReceipt)
            return
        }
        var orders = [Transaction]()
        for await result in Transaction.currentEntitlements {
            if case .verified(let tx) = result, valid(tx) { orders.append(tx) }
        }
        for id in StoreID.products {
            if case .verified(let tx) = await Transaction.latest(for: id), valid(tx) { orders.append(tx) }
        }
        guard token == revision else { return }
        let incoming = Array(pendingTransactions.values)
        let incomingKeys = Set(pendingTransactions.keys)
        // A single verified account must own the whole snapshot.
        let all = orders + incoming
        let environments = Set(all.map { $0.environment.rawValue })
        let accounts = Set(all.map { $0.appTransactionID }.filter { !$0.isEmpty })
        if (verifiedOwner ?? owner)?.account.isEmpty != false {
            guard environments.count <= 1, accounts.count <= 1 else {
                rejectApp(.accountChanged)
                return
            }
        }
        // Promote an anonymous snapshot to the sole verified non-empty account before loading Keychain
        // so historical anonymous cache can never be merged into a different concrete account.
        if verifiedOwner == nil, let env = environments.first, accounts.count == 1, let acct = accounts.first {
            verifiedOwner = StoreOwner(environment: env, account: acct)
        }
        // No suspension or publication from cache selection through the final
        // merge. A stale expired/refunded state must not discard Finder URLs.
        var lastStateWarning = false
        if let verifiedOwner {
            appRejected = false
            select(verifiedOwner)
            // Always record the latest verified owner in protected storage even when locked
            // so a subsequent offline launch cannot fall back to a previously unlocked account.
            if !verifiedOwner.rememberAsLastValidated() {
                if !StoreOwner.clearLastState(for: verifiedOwner.environment) {
                    lastStateWarning = true
                }
            }
        } else if owner == nil && all.isEmpty && !appRejected,
                  let (cachedOwner, cachedRecord) = StoreOwner.loadLastValidated() {
            // Offline cold launch fallback: restricted to the active build's distribution environment.
            owner = cachedOwner
            ownerLoadFailed = false
            record = cachedRecord
            lastSave = Date()
        }
        // A completed offline snapshot also supersedes the initial timeout.
        // Rejected app proofs and account conflicts returned above.
        verificationNoticeMessage = lastStateWarning ? .lastStateSaveFailed : nil
        var updated = false
        for tx in orders where accept(tx) { updated = true }
        let accepted = incoming.filter { accept($0) }
        // Apply all revisions together so an older active snapshot cannot
        // briefly re-enable a refunded order while processing the same batch.
        let persistedSafely = reconcile(forceSave: updated || !accepted.isEmpty)
        if accepted.count != incoming.count {
            noticeMessage = .transactionAccountMismatch
        } else if !accepted.isEmpty {
            noticeMessage = access == .locked ? .transactionNotActiveYet : nil
        }
        // Remove processed incoming revisions synchronously before suspending on finish().
        // If revocation/expiry failed both save and cache cleanup, keep accepted transactions unfinished
        // so StoreKit can re-deliver them on the next launch or refresh.
        let acceptedKeys = Set(accepted.map { Self.transactionRevisionKey($0) })
        let keysToRemove = persistedSafely ? incomingKeys : incomingKeys.subtracting(acceptedKeys)
        for key in keysToRemove {
            pendingTransactions.removeValue(forKey: key)
        }
        if persistedSafely {
            for tx in accepted {
                let key = Self.transactionRevisionKey(tx)
                if finishedTransactionKeys.insert(key).inserted {
                    await tx.finish()
                }
            }
        }
    }

    private func rejectApp(_ reason: StoreNoticeMessage) {
        expiryTimer?.cancel()
        pendingTransactions.removeAll()
        if let env = owner?.environment ?? StoreOwner.offlineFallbackEnvironment() {
            if !StoreOwner.saveLastState(StoreOwner.LastOwnerState(account: "", rejected: true), for: env) {
                _ = StoreOwner.clearLastState(for: env)
            }
        }
        appRejected = true
        owner = nil
        ownerLoadFailed = false
        record = StoreRecord()
        access = .locked
        verificationNoticeMessage = reason
    }

    private func select(_ selected: StoreOwner) {
        if owner == selected && !ownerLoadFailed { return }
        let sameOwner = (owner == selected)
        owner = selected
        switch selected.loadResult() {
        case .found(let loaded):
            if sameOwner {
                var merged = loaded
                merged.merge(record)
                record = merged
            } else {
                record = loaded
            }
            ownerLoadFailed = false
        case .notFound:
            if !sameOwner { record = StoreRecord() }
            ownerLoadFailed = false
        case .failed:
            if !sameOwner { record = StoreRecord() }
            ownerLoadFailed = true
        }
        lastSave = .distantPast
    }

    private func valid(_ tx: Transaction) -> Bool {
        tx.appBundleID == StoreID.bundle && tx.productType == .nonConsumable &&
            StoreID.environments.contains(tx.environment.rawValue) && StoreID.products.contains(tx.productID)
    }

    private func accept(_ tx: Transaction) -> Bool {
        let scope = StoreOwner(environment: tx.environment.rawValue, account: tx.appTransactionID)
        guard !appRejected, valid(tx), owner?.accepts(scope) ?? true else { return false }
        if owner == nil {
            select(scope)
        }
        record.merge(StoreOrder(product: tx.productID, originalID: tx.originalID,
                                start: min(tx.originalPurchaseDate, tx.purchaseDate),
                                signed: tx.signedDate, revoked: tx.revocationDate != nil))
        return true
    }

    @discardableResult
    func reconcile(forceSave: Bool = false) -> Bool {
        let now = Date()
        let next = record.access(at: now)
        let changed = next != access
        var persistedSafely = true
        if let owner {
            if ownerLoadFailed {
                // Never overwrite an unreadable Keychain item (which could contain a refund tombstone).
                if next == .revoked || next == .expired {
                    if !owner.invalidate() {
                        verificationNoticeMessage = .cacheCleanupFailed
                        persistedSafely = false
                    }
                }
            } else if forceSave || (next != .locked && (changed || now.timeIntervalSince(lastSave) > 60)) {
                if owner.save(record) {
                    lastSave = now
                } else if next == .revoked || next == .expired {
                    if !owner.invalidate() {
                        verificationNoticeMessage = .cacheCleanupFailed
                        persistedSafely = false
                    }
                }
            }
        }
        guard changed else { return persistedSafely }
        access = next
        expiryTimer?.cancel()
        if case .trial(let end) = next {
            expiryTimer = Task { [weak self] in
                while !Task.isCancelled {
                    let delay = min(60, max(0.05, end.timeIntervalSinceNow))
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    self?.reconcile()
                }
            }
        }
        return persistedSafely
    }

    func allowsWork() -> Bool {
        guard access != .checking else { return false }
        reconcile()
        return access.allowsWork(at: Date())
    }

    private func receive(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let tx) = result, valid(tx) else {
            noticeMessage = .transactionVerificationFailed
            return
        }
        let key = Self.transactionRevisionKey(tx)
        pendingTransactions[key] = tx
        await refresh()
    }

    func buy(_ id: String) async {
        guard !busy, !paymentsRestricted, !appRejected, access != .lifetime, access != .checking,
              let product = products[id],
              id == StoreID.lifetime || (id == StoreID.trial && canTry) else { return }
        busy = true
        noticeMessage = nil
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result): await receive(result)
            case .pending: noticeMessage = .purchasePending
            case .userCancelled: break
            @unknown default: noticeMessage = .transactionIncomplete
            }
        } catch {
            noticeMessage = .purchaseFailed
        }
    }

    func restore() async {
        guard !busy else { return }
        busy = true
        noticeMessage = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            switch access {
            case .locked:
                noticeMessage = .restoreNotFound
            case .expired:
                noticeMessage = .restoreTrialExpired
            case .revoked:
                noticeMessage = .restoreRevoked
            default:
                break
            }
        } catch {
            noticeMessage = .restoreFailed
        }
    }
}
#endif
