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
        print("PASS: trial boundary, rollback, restoration, refunds, replay and repurchase")
    }
}
