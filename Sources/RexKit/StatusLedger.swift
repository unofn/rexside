import Foundation
import RexsideCore

/// One program status event of a terminal block.
enum StatusChange: Sendable, Equatable {
    /// `program_status_changed`: the record with this id now reads `record`.
    case set(id: String, record: StatusRecord)
    /// `program_status_removed`: these records are gone.
    case removed(ids: [String])
}

/// The program status records of every block, combined from full reads (`program_status`) and events the
/// way the control API asks ("Combining Results With Events"):
///
/// - A read's response `seq` says which events it already includes: later events at or below it are skipped.
/// - While a read is in flight, the block's events are held, then replayed on top of the result, so a
///   record that an event removed can't come back from a read that started earlier.
///
/// `seq` counts events on one connection; make a new ledger for each connection.
struct StatusLedger: Sendable {
    private(set) var records: [BlockID: [String: StatusRecord]] = [:]
    /// The newest event seq that the block's records reflect.
    private var appliedSeq: [BlockID: Int] = [:]
    /// Events held while a read of the block is in flight.
    private var held: [BlockID: [(seq: Int, change: StatusChange)]] = [:]

    /// Applies a full read of the block's records, taken at response `seq`.
    mutating func load(_ recs: [StatusRecord], block: BlockID, seq: Int) {
        records[block] = recs.isEmpty ? nil : Dictionary(recs.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        appliedSeq[block] = max(appliedSeq[block] ?? 0, seq)
    }

    /// Starts holding the block's events until `endRead`.
    mutating func beginRead(_ block: BlockID) {
        if held[block] == nil { held[block] = [] }
    }

    /// Ends a read: applies its result (nil when it failed), then the events held meanwhile.
    /// Returns false when nothing was waiting for this read (the block was forgotten in between).
    @discardableResult
    mutating func endRead(_ block: BlockID, result: (records: [StatusRecord], seq: Int)?) -> Bool {
        guard let pending = held.removeValue(forKey: block) else { return false }
        if let result { load(result.records, block: block, seq: result.seq) }
        for e in pending { applyNow(e.change, block: block, seq: e.seq) }
        return true
    }

    var isReading: Set<BlockID> { Set(held.keys) }

    /// Applies an event. Returns true when the block's records changed now (false when the event was held
    /// for a read in flight or was already part of a read).
    @discardableResult
    mutating func apply(_ change: StatusChange, block: BlockID, seq: Int) -> Bool {
        if held[block] != nil {
            held[block]?.append((seq, change))
            return false
        }
        return applyNow(change, block: block, seq: seq)
    }

    @discardableResult
    private mutating func applyNow(_ change: StatusChange, block: BlockID, seq: Int) -> Bool {
        if let done = appliedSeq[block], seq <= done { return false }
        appliedSeq[block] = seq
        switch change {
        case .set(let id, let record):
            var r = record
            r.id = id
            records[block, default: [:]][id] = r
        case .removed(let ids):
            for id in ids { records[block]?[id] = nil }
            if records[block]?.isEmpty == true { records[block] = nil }
        }
        return true
    }

    /// Drops everything about a block that closed or left (a read in flight for it is then ignored).
    mutating func forget(_ block: BlockID) {
        records[block] = nil
        appliedSeq[block] = nil
        held[block] = nil
    }
}
