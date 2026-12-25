#if OPENBLT2_APPSTORE
import Foundation
import Security
import StoreKit

/// Never combine a TestFlight receipt with a production purchase or another account.
struct StoreOwner: Hashable {
    let environment: String
    let account: String

    func accepts(_ other: StoreOwner) -> Bool {
        environment == other.environment &&
            (account.isEmpty || other.account.isEmpty || account == other.account)
    }

    // A random per-installation key keeps stale grants inaccessible on reinstall.
    // StoreKit restores the original transaction (including its original trial date).
    private var marker: URL {
        URL.applicationSupportDirectory.appending(path: "OpenBLT2-Store-\(environment)")
    }

    private func query(create: Bool) throws -> [String: Any] {
        let installation: UUID
        if let data = try? Data(contentsOf: marker),
           let value = UUID(uuidString: String(decoding: data, as: UTF8.self)) {
            installation = value
        } else if create {
            installation = UUID()
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(installation.uuidString.utf8).write(to: marker, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var file = marker
            try? file.setResourceValues(values)
        } else {
            throw CocoaError(.fileNoSuchFile)
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: StoreID.bundle + ".access.v1",
            kSecAttrAccount as String: "\(environment):\(installation.uuidString):\(account)",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    func load() -> StoreRecord? {
        guard var q = try? query(create: false) else { return nil }
        q[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess,
              let bytes = data as? Data else { return nil }
        return try? JSONDecoder().decode(StoreRecord.self, from: bytes)
    }

    func save(_ record: StoreRecord) -> Bool {
        guard let q = try? query(create: true), let data = try? JSONEncoder().encode(record) else { return false }
        let attrs = [kSecValueData as String: data] as [String: Any]
        let status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var insert = q
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
    }

    func invalidate() {
        let old = try? query(create: false)
        try? FileManager.default.removeItem(at: marker)
        if let old { SecItemDelete(old as CFDictionary) }
    }
}

@MainActor
final class StorePurchases: ObservableObject {
    @Published private(set) var access = StoreAccess.checking
    @Published private(set) var products = [String: Product]()
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var verificationNotice: String?
    @Published private(set) var loading = false

    private var owner: StoreOwner?
    private var record = StoreRecord()
    private var started = false
    private var appRejected = false
    private var revision = 0
    // A foreground refresh may supersede the refresh started by a purchase.
    // Only the winning snapshot consumes these already verified notifications.
    private var pendingTransactions: [Transaction] = []
    private var catalogRevision = 0
    private var expiryTimer: Task<Void, Never>?
    private var lastSave = Date.distantPast

    var price: String? { products[StoreID.lifetime]?.displayPrice }
    var canBuy: Bool { !appRejected && access != .checking && access != .lifetime && price != nil }
    var canTry: Bool {
        !appRejected && access == .locked && products[StoreID.trial]?.price == 0 && price != nil
    }

    func start() {
        guard !started else { return }
        started = true
        guard Bundle.main.bundleIdentifier == StoreID.bundle else {
            access = .locked
            notice = "应用标识不正确，无法验证购买。"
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
                verificationNotice = "暂时无法连接 App Store，请重新检查或恢复购买。"
                access = .locked
            }
        }
        let app = try? await AppTransaction.shared
        guard token == revision else { return }
        var verifiedOwner: StoreOwner?
        if let app {
            guard case .verified(let proof) = app,
                  proof.bundleID == StoreID.bundle, proof.revocationDate == nil,
                  StoreID.environments.contains(proof.environment.rawValue) else {
                rejectApp("未能验证 App Store 凭证，请重试或恢复购买。")
                return
            }
            verifiedOwner = StoreOwner(environment: proof.environment.rawValue, account: proof.appTransactionID)
        } else if appRejected {
            rejectApp("请联网重新验证 App Store 凭证后恢复购买。")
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
        let incoming = pendingTransactions
        pendingTransactions.removeAll()
        // A single verified account must own the whole snapshot.
        if (verifiedOwner ?? owner)?.account.isEmpty != false {
            let all = orders + incoming
            let environments = Set(all.map { $0.environment.rawValue })
            let accounts = Set(all.map { $0.appTransactionID }.filter { !$0.isEmpty })
            guard environments.count <= 1, accounts.count <= 1 else {
                rejectApp("账户发生了变化，请重新检查购买。")
                return
            }
        }
        // No suspension or publication from cache selection through the final
        // merge. A stale expired/refunded state must not discard Finder URLs.
        if let verifiedOwner {
            appRejected = false
            select(verifiedOwner)
        }
        // A completed offline snapshot also supersedes the initial timeout.
        // Rejected app proofs and account conflicts returned above.
        verificationNotice = nil
        var updated = false
        for tx in orders where accept(tx) { updated = true }
        let accepted = incoming.filter { accept($0) }
        // Apply all revisions together so an older active snapshot cannot
        // briefly re-enable a refunded order while processing the same batch.
        reconcile(forceSave: updated || !accepted.isEmpty)
        if accepted.count != incoming.count {
            notice = "交易与当前商店账户不匹配，请确认账户后恢复购买。"
        } else if !accepted.isEmpty {
            notice = access == .locked ? "交易尚未生效，请重新检查购买。" : nil
        }
        for tx in accepted { await tx.finish() }
    }

    private func rejectApp(_ reason: String) {
        expiryTimer?.cancel()
        pendingTransactions.removeAll()
        appRejected = true
        owner = nil
        record = StoreRecord()
        access = .locked
        verificationNotice = reason
    }

    private func select(_ selected: StoreOwner) {
        guard owner != selected else { return }
        owner = selected
        record = selected.load() ?? StoreRecord()
        lastSave = .distantPast
    }

    private func valid(_ tx: Transaction) -> Bool {
        tx.appBundleID == StoreID.bundle && tx.productType == .nonConsumable &&
            StoreID.environments.contains(tx.environment.rawValue) && StoreID.products.contains(tx.productID)
    }

    private func accept(_ tx: Transaction) -> Bool {
        let scope = StoreOwner(environment: tx.environment.rawValue, account: tx.appTransactionID)
        guard !appRejected, valid(tx), owner?.accepts(scope) ?? true else { return false }
        if owner == nil { select(scope) }
        record.merge(StoreOrder(product: tx.productID, originalID: tx.originalID,
                                start: min(tx.originalPurchaseDate, tx.purchaseDate),
                                signed: tx.signedDate, revoked: tx.revocationDate != nil))
        return true
    }

    func reconcile(forceSave: Bool = false) {
        let now = Date()
        let next = record.access(at: now)
        let changed = next != access
        if let owner, forceSave || (next != .locked && (changed || now.timeIntervalSince(lastSave) > 60)) {
            if owner.save(record) {
                lastSave = now
            } else if next == .revoked || next == .expired {
                owner.invalidate()
            }
        }
        guard changed else { return }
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
    }

    func allowsWork() -> Bool {
        guard access != .checking else { return false }
        reconcile()
        return access.allowsWork(at: Date())
    }

    private func receive(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let tx) = result, valid(tx) else {
            notice = "未能验证交易，请恢复购买。"
            return
        }
        pendingTransactions.append(tx)
        await refresh()
    }

    func buy(_ id: String) async {
        guard !busy, !appRejected, access != .lifetime, access != .checking, let product = products[id],
              id == StoreID.lifetime || (id == StoreID.trial && canTry) else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result): await receive(result)
            case .pending: notice = "正在等待 Apple 确认，批准后将自动解锁。"
            case .userCancelled: break
            @unknown default: notice = "交易尚未完成，请稍后恢复购买。"
            }
        } catch {
            notice = "购买未完成，请检查 App Store 连接后重试。"
        }
    }

    func restore() async {
        guard !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if access == .locked { notice = "未找到有效购买，请确认使用了原购买账户。" }
        } catch {
            notice = "恢复购买未完成，请检查 App Store 账户后重试。"
        }
    }
}
#endif
