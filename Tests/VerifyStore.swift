import Foundation

@main
struct VerifyStore {
    static func main() throws {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let end = first.addingTimeInterval(72 * 60 * 60)
        let halfway = first.addingTimeInterval(36 * 60 * 60)
        func order(_ id: String, _ number: UInt64, _ date: Date, revoked: Bool = false) -> StoreOrder {
            StoreOrder(product: id, originalID: number, start: date, signed: date, revoked: revoked)
        }
        var blank = StoreRecord()
        precondition(blank.access(at: first) == .locked)
        blank.merge(order("another.app.lifetime", 1, first))
        precondition(blank.access(at: first) == .locked)
        precondition(!StoreAccess.checking.allowsWork(at: first))

        var record = blank
        let trial = order(StoreID.trial, 0, first)
        record.merge(trial)
        precondition(record.access(at: first) == .trial(until: end))
        record.merge(order(StoreID.trial, 0, halfway))
        precondition(record.access(at: halfway) == .trial(until: end))
        var rollback = record
        precondition(rollback.access(at: first) == .expired)
        precondition(rollback.access(at: halfway) == .expired)
        var future = blank
        future.merge(trial)
        for offset in [-300.0, -1.0, 0.0, 60.0] {
            let now = first.addingTimeInterval(offset)
            let access = future.access(at: now)
            precondition(access == .trial(until: end) && access.allowsWork(at: now))
        }
        var restored = try JSONDecoder().decode(StoreRecord.self, from: JSONEncoder().encode(future))
        restored.merge(trial)
        precondition(restored.access(at: halfway) == .trial(until: end))
        var largeSkew = blank
        largeSkew.merge(trial)
        precondition(largeSkew.access(at: first.addingTimeInterval(-301)) == .expired)
        precondition(!StoreAccess.trial(until: end).allowsWork(at: first.addingTimeInterval(-301)))
        precondition(future.access(at: end) == .expired)
        precondition(record.access(at: end.addingTimeInterval(-1)).allowsWork(at: end.addingTimeInterval(-1)))
        precondition(record.access(at: end) == .expired)
        record.merge(trial)
        precondition(record.access(at: first) == .expired)

        let bought = order(StoreID.lifetime, 1, halfway)
        record.merge(bought)
        precondition(record.access(at: end) == .lifetime)
        var cached = try JSONDecoder().decode(StoreRecord.self, from: JSONEncoder().encode(record))
        precondition(cached.access(at: end) == .lifetime)
        cached.merge(order(StoreID.lifetime, 1, halfway, revoked: true))
        cached.merge(bought)
        precondition(cached.access(at: end) == .revoked)
        cached.merge(order(StoreID.lifetime, 2, end))
        precondition(cached.access(at: end) == .lifetime)
        var withdrawn = blank
        withdrawn.merge(trial)
        withdrawn.merge(order(StoreID.trial, 0, first, revoked: true))
        precondition(withdrawn.access(at: first) == .expired)

        // Verify StoreRecord.merge(_ other: StoreRecord) preserves refund tombstones, earliest trial, and highest watermark.
        var recA = StoreRecord()
        recA.merge(order(StoreID.lifetime, 88, first))
        var recB = StoreRecord()
        recB.merge(order(StoreID.lifetime, 88, halfway, revoked: true))
        recB.merge(order(StoreID.trial, 10, first))
        var merged1 = recA
        merged1.merge(recB)
        var merged2 = recB
        merged2.merge(recA)
        precondition(merged1.access(at: halfway) == .revoked && merged2.access(at: halfway) == .revoked)
        precondition(merged1 == merged2)

        #if !DEBUG
        precondition(!StoreID.environments.contains("Xcode"), "Release build must not accept Xcode StoreKit environment")
        #endif

        // Verify macOS offline fallback environment resolution across MAS Production, TestFlight/Sandbox, and Xcode.
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("OpenBLT2-StoreEnv-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let prodBundle = root.appendingPathComponent("Prod.app", isDirectory: true)
        try fm.createDirectory(at: prodBundle.appendingPathComponent("Contents/_MASReceipt"), withIntermediateDirectories: true)
        let prodReceipt = prodBundle.appendingPathComponent("Contents/_MASReceipt/receipt")
        try Data("ProductionReceiptBytes".utf8).write(to: prodReceipt)
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: prodBundle, receiptURL: prodReceipt, isDebugBuild: false) == "Production")
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: prodBundle, receiptURL: nil, isDebugBuild: false) == "Production")
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: prodBundle, receiptURL: nil, isDebugBuild: true) == "Xcode")

        // Real macOS provisioning profile lives at Contents/embedded.provisionprofile (NOT Contents/Resources/)
        let tfBundle = root.appendingPathComponent("TestFlight.app", isDirectory: true)
        try fm.createDirectory(at: tfBundle.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try Data("profile".utf8).write(to: tfBundle.appendingPathComponent("Contents/embedded.provisionprofile"))
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: tfBundle, receiptURL: nil, isDebugBuild: false) == "Sandbox")
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: tfBundle, receiptURL: nil, isDebugBuild: true) == "Sandbox")

        // macOS _MASReceipt/receipt containing ProductionSandbox token resolves to Sandbox even without profile
        let sbReceiptBundle = root.appendingPathComponent("SandboxReceipt.app", isDirectory: true)
        try fm.createDirectory(at: sbReceiptBundle.appendingPathComponent("Contents/_MASReceipt"), withIntermediateDirectories: true)
        let sbReceipt = sbReceiptBundle.appendingPathComponent("Contents/_MASReceipt/receipt")
        try Data("...ProductionSandbox...".utf8).write(to: sbReceipt)
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: sbReceiptBundle, receiptURL: sbReceipt, isDebugBuild: false) == "Sandbox")

        // Xcode StoreKit debug sandboxReceipt stays Xcode in Debug and Sandbox in Release
        let xcodeReceiptDir = root.appendingPathComponent("StoreKit", isDirectory: true)
        try fm.createDirectory(at: xcodeReceiptDir, withIntermediateDirectories: true)
        let xcodeReceipt = xcodeReceiptDir.appendingPathComponent("sandboxReceipt")
        try Data("xcode".utf8).write(to: xcodeReceipt)
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: prodBundle, receiptURL: xcodeReceipt, isDebugBuild: true) == "Xcode")
        precondition(StoreEnvironmentResolver.offlineFallbackEnvironment(bundleURL: prodBundle, receiptURL: xcodeReceipt, isDebugBuild: false) == "Sandbox")

        // P2-3: StoreOffer must not show misleading "some products unavailable" when appRejected or verificationNotice is active.
        precondition(!StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: true, hasVerificationNotice: true,
            hasLifetimeProduct: true, hasTrialProduct: true
        ), "P2-3: appRejected with available products must not show unavailable products notice")
        precondition(!StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: true, hasVerificationNotice: true,
            hasLifetimeProduct: false, hasTrialProduct: false
        ), "P2-3: appRejected without products must defer to verificationNotice")
        precondition(!StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: true,
            hasLifetimeProduct: false, hasTrialProduct: false
        ), "P2-3: active verificationNotice (e.g. timeout) must not duplicate unavailable products notice")
        precondition(!StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: false,
            hasLifetimeProduct: true, hasTrialProduct: true
        ))
        precondition(StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: false,
            hasLifetimeProduct: true, hasTrialProduct: false
        ), "P2-3: locked state with missing trial product must show unavailable notice")
        precondition(StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: false,
            hasLifetimeProduct: false, hasTrialProduct: true
        ), "P2-3: locked state with missing lifetime product must show unavailable notice")
        for nonLocked: StoreAccess in [.expired, .revoked, .trial(until: end)] {
            precondition(!nonLocked.showsUnavailableProductsNotice(
                paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: false,
                hasLifetimeProduct: true, hasTrialProduct: false
            ), "P2-3: non-locked state does not require trial product")
            precondition(nonLocked.showsUnavailableProductsNotice(
                paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: false,
                hasLifetimeProduct: false, hasTrialProduct: false
            ), "P2-3: non-locked state missing lifetime product must show unavailable notice")
        }
        precondition(!StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: true, loading: false, appRejected: false, hasVerificationNotice: false,
            hasLifetimeProduct: false, hasTrialProduct: false
        ))
        precondition(!StoreAccess.locked.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: true, appRejected: false, hasVerificationNotice: false,
            hasLifetimeProduct: false, hasTrialProduct: false
        ))
        precondition(!StoreAccess.checking.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: false,
            hasLifetimeProduct: false, hasTrialProduct: false
        ))
        precondition(!StoreAccess.lifetime.showsUnavailableProductsNotice(
            paymentsRestricted: false, loading: false, appRejected: false, hasVerificationNotice: false,
            hasLifetimeProduct: false, hasTrialProduct: false
        ))

        // P2-1: Trial banner / offer sheet presentation must respect busy, cropping, file panel, and modal sheet guards.
        let activeTrial = StoreAccess.trial(until: end)
        precondition(activeTrial.canPresentOffer(
            isBusy: false, isCropping: false, isPresentingFilePanel: false, isModalSheetPresented: false, at: halfway))
        precondition(!activeTrial.canPresentOffer(
            isBusy: true, isCropping: false, isPresentingFilePanel: false, isModalSheetPresented: false, at: halfway))
        precondition(!activeTrial.canPresentOffer(
            isBusy: false, isCropping: true, isPresentingFilePanel: false, isModalSheetPresented: false, at: halfway))
        precondition(!activeTrial.canPresentOffer(
            isBusy: false, isCropping: false, isPresentingFilePanel: true, isModalSheetPresented: false, at: halfway))
        precondition(!activeTrial.canPresentOffer(
            isBusy: false, isCropping: false, isPresentingFilePanel: false, isModalSheetPresented: true, at: halfway))
        precondition(!activeTrial.canPresentOffer(
            isBusy: false, isCropping: false, isPresentingFilePanel: false, isModalSheetPresented: false, at: end))
        precondition(!StoreAccess.expired.canPresentOffer(
            isBusy: false, isCropping: false, isPresentingFilePanel: false, isModalSheetPresented: false, at: halfway))
        precondition(StoreAccess.lifetime.canPresentOffer(
            isBusy: false, isCropping: false, isPresentingFilePanel: false, isModalSheetPresented: false, at: halfway))

        print("PASS: trial boundary, rollback, restoration, refunds, replay, record merge, offline env resolution, release environments, repurchase, unavailable-product notice and offer guards")
    }
}
