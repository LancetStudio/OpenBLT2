#if OPENBLT2_APPSTORE
import Foundation

enum StoreID {
    static let bundle = "com.siweili.product0004"
    static let trial = bundle + ".trial3days"
    static let lifetime = bundle + ".lifetime"
    static let products = [trial, lifetime]
    static let duration: TimeInterval = 72 * 3600
    static let clockTolerance: TimeInterval = 300
    #if DEBUG
    static let environments: Set<String> = ["Production", "Sandbox", "Xcode"]
    #else
    static let environments: Set<String> = ["Production", "Sandbox"]
    #endif
}

enum StoreEnvironmentResolver {
    /// Resolves the expected StoreKit environment for offline cold-launch Keychain lookup on macOS.
    /// Checks receipt environment first (handling macOS `_MASReceipt/receipt` sandbox tokens and
    /// `sandboxReceipt`), then `Contents/embedded.provisionprofile` (the real macOS bundle path,
    /// NOT `Contents/Resources/`). Release builds never return `"Xcode"`.
    static func offlineFallbackEnvironment(
        bundleURL: URL = Bundle.main.bundleURL,
        receiptURL: URL? = nil,
        isDebugBuild: Bool = {
            #if DEBUG
            return true
            #else
            return false
            #endif
        }()
    ) -> String? {
        let fm = FileManager.default
        let effectiveReceiptURL = receiptURL ?? bundleURL.appendingPathComponent("Contents/_MASReceipt/receipt")
        if fm.fileExists(atPath: effectiveReceiptURL.path) {
            let name = effectiveReceiptURL.lastPathComponent
            if name == "sandboxReceipt" {
                if isDebugBuild, effectiveReceiptURL.deletingLastPathComponent().lastPathComponent == "StoreKit" {
                    return "Xcode"
                }
                return "Sandbox"
            }
            if name == "receipt", let data = try? Data(contentsOf: effectiveReceiptURL, options: .mappedIfSafe) {
                if data.range(of: Data("ProductionSandbox".utf8)) != nil
                    || data.range(of: Data("ProductionVPPSandbox".utf8)) != nil
                {
                    return "Sandbox"
                }
            }
        }
        let profileURL = bundleURL.appendingPathComponent("Contents/embedded.provisionprofile")
        let hasProvisioningProfile = fm.fileExists(atPath: profileURL.path)
        if isDebugBuild {
            return hasProvisioningProfile ? "Sandbox" : "Xcode"
        }
        return hasProvisioningProfile ? "Sandbox" : "Production"
    }
}

enum StoreAccess: Equatable, Sendable {
    case checking, locked, expired, revoked, lifetime
    case trial(until: Date)

    func allowsWork(at now: Date) -> Bool {
        switch self {
        case .lifetime: true
        case .trial(let end): now >= end.addingTimeInterval(-StoreID.duration - StoreID.clockTolerance) && now < end
        default: false
        }
    }

    /// Determines whether StoreOffer should display the "some products unavailable" fallback notice.
    /// Checks actual product availability instead of `!canTry` so receipt/account rejections never
    /// masquerade as missing App Store products.
    func showsUnavailableProductsNotice(
        paymentsRestricted: Bool,
        loading: Bool,
        appRejected: Bool,
        hasVerificationNotice: Bool,
        hasLifetimeProduct: Bool,
        hasTrialProduct: Bool
    ) -> Bool {
        guard self != .checking, self != .lifetime else { return false }
        guard !paymentsRestricted, !loading, !appRejected, !hasVerificationNotice else { return false }
        let missingTrial = (self == .locked) && !hasTrialProduct
        return !hasLifetimeProduct || missingTrial
    }

    /// Determines whether presenting the in-workspace StoreOffer sheet is permitted.
    func canPresentOffer(
        isBusy: Bool,
        isCropping: Bool,
        isPresentingFilePanel: Bool,
        isModalSheetPresented: Bool,
        at now: Date
    ) -> Bool {
        allowsWork(at: now) && !isBusy && !isCropping && !isPresentingFilePanel && !isModalSheetPresented
    }
}

/// A snapshot of a verified non-consumable. Never construct from an unverified StoreKit result.
struct StoreOrder: Sendable {
    let product: String
    let originalID: UInt64
    let start: Date
    let signed: Date
    let revoked: Bool
}

/// Scoped to one app, StoreKit environment and Apple app transaction ID.
/// Empty entitlement queries do not erase a purchase. Only a verified revocation does.
struct StoreRecord: Codable, Equatable, Sendable {
    private(set) var lifetime: Set<UInt64> = []
    private(set) var refunds: Set<UInt64> = []
    private(set) var trialStart: Date?
    private(set) var highWater: Date?
    private(set) var expired = false

    mutating func merge(_ order: StoreOrder) {
        // A verified first Xcode purchase legitimately uses originalID zero.
        guard StoreID.products.contains(order.product) else { return }
        if order.product == StoreID.lifetime {
            if order.revoked {
                refunds.insert(order.originalID)
                lifetime.remove(order.originalID)
                expired = true
            } else if !refunds.contains(order.originalID) {
                lifetime.insert(order.originalID)
            }
        } else {
            if order.revoked { expired = true }
            guard order.start.timeIntervalSince1970 > 0, order.start <= order.signed else { return }
            trialStart = min(trialStart ?? order.start, order.start)
            highWater = max(highWater ?? order.signed, order.signed)
        }
    }

    mutating func merge(_ other: StoreRecord) {
        refunds.formUnion(other.refunds)
        lifetime.formUnion(other.lifetime)
        lifetime.subtract(refunds)
        if let otherStart = other.trialStart {
            trialStart = min(trialStart ?? otherStart, otherStart)
        }
        if let otherHigh = other.highWater {
            highWater = max(highWater ?? otherHigh, otherHigh)
        }
        if other.expired || !refunds.isEmpty {
            expired = true
        }
    }

    mutating func access(at now: Date) -> StoreAccess {
        if !lifetime.isEmpty { return .lifetime }
        if !refunds.isEmpty { return .revoked }
        if expired { return .expired }
        guard let start = trialStart else { return .locked }
        let end = start.addingTimeInterval(StoreID.duration)
        let latest = max(highWater ?? start, now)
        // A signed purchase can be slightly ahead of the Mac's clock. Use the
        // same tolerance as subsequent checks, without moving the expiry date.
        guard now >= latest.addingTimeInterval(-StoreID.clockTolerance), latest < end else {
            expired = true
            return .expired
        }
        highWater = latest
        return .trial(until: end)
    }
}
#endif
