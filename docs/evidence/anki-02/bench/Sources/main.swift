import Foundation
import LensCore

// Deterministic 7,000-card synthetic history. This mirrors the generator in
// prototype/Tests/LensCoreTests/AnkiObservedRecallTests.swift (same seed, same
// event shapes) and is retained in evidence with the release benchmark.
private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }
}

private func makeSynthetic7000CardHistory() -> [AnkiReviewRecord] {
    let cardCount = 7000
    let dayMs: Int64 = 86_400_000
    let start: Int64 = 1_767_225_600_000
    var rng = SplitMix64(state: 0x5EED_A11C_E002)
    var records: [AnkiReviewRecord] = []
    records.reserveCapacity(cardCount * 16)
    var duplicates: [AnkiReviewRecord] = []
    var nextID: Int64 = 1

    for card in 1...cardCount {
        let cardID = Int64(card)
        var day = card % 28
        var priorDays: Int64 = Int64(1 + (card % 7))
        let reviewCount = 12 + (card % 5)
        for step in 0..<reviewCount {
            day = min(day + 1 + ((card + step) % 3), 160)
            let hour = 5 + rng.int(17)
            let minute = rng.int(60)
            let ms = start + Int64(day) * dayMs + Int64(hour) * 3_600_000 + Int64(minute) * 60_000
            let passRoll = rng.int(100)
            let rating: AnkiReviewRating
            if passRoll < 14 {
                rating = .again
            } else if passRoll < 24 {
                rating = .hard
            } else if passRoll < 84 {
                rating = .good
            } else {
                rating = .easy
            }
            let previous = AnkiReviewInterval(value: priorDays, unit: .days)
            let nextInterval: Int64 = rating == .again ? 1 : max(1, priorDays + Int64(1 + rng.int(5)))
            let elapsed: Int64? = nextID % 97 == 0 ? nil : Int64(900 + rng.int(35_000))
            let review = AnkiReviewRecord(
                id: nextID, cardID: cardID, answeredAtMilliseconds: ms, rating: rating,
                interval: AnkiReviewInterval(value: min(nextInterval, 365), unit: .days),
                previousInterval: previous, factorValue: Int64(2100 + rng.int(700)),
                elapsedMilliseconds: elapsed, kind: .review, syncSequence: Int64(-1 + rng.int(4)))
            records.append(review)
            nextID += 1
            if card % 113 == 0 && step == 3 {
                duplicates.append(review)
            }
            if card % 5 == 0 && step == reviewCount / 2 {
                records.append(
                    AnkiReviewRecord(
                        id: nextID, cardID: cardID, answeredAtMilliseconds: ms + 45 * 60_000,
                        rating: .hard, interval: AnkiReviewInterval(value: priorDays, unit: .days),
                        previousInterval: previous, factorValue: 2350,
                        elapsedMilliseconds: Int64(1500 + rng.int(5000)), kind: .review,
                        syncSequence: 0))
                nextID += 1
            }
            if rating == .again && card % 3 == 0 {
                records.append(
                    AnkiReviewRecord(
                        id: nextID, cardID: cardID, answeredAtMilliseconds: ms + 20 * 60_000,
                        rating: .good, interval: AnkiReviewInterval(value: 1, unit: .days),
                        previousInterval: AnkiReviewInterval(value: min(priorDays, 365), unit: .days),
                        factorValue: 1800, elapsedMilliseconds: Int64(2000 + rng.int(3000)),
                        kind: .relearning, syncSequence: 0))
                nextID += 1
            }
            priorDays = min(max(nextInterval, 1), 60)
        }

        let baseDay = Int64(card % 28)
        if card % 53 == 0 {
            records.append(
                AnkiReviewRecord(
                    id: nextID, cardID: cardID,
                    answeredAtMilliseconds: start + baseDay * dayMs + 9 * 3_600_000,
                    rating: .good, interval: AnkiReviewInterval(value: 1, unit: .days),
                    previousInterval: AnkiReviewInterval(value: 0, unit: .days), factorValue: 2500,
                    elapsedMilliseconds: Int64(2500 + rng.int(4000)), kind: .learning, syncSequence: 0))
            nextID += 1
        }
        if card % 71 == 0 {
            records.append(
                AnkiReviewRecord(
                    id: nextID, cardID: cardID,
                    answeredAtMilliseconds: start + baseDay * dayMs + 18 * 3_600_000,
                    rating: .good, interval: AnkiReviewInterval(value: 2, unit: .days),
                    previousInterval: AnkiReviewInterval(value: 30, unit: .days), factorValue: 2500,
                    elapsedMilliseconds: Int64(3000 + rng.int(4000)), kind: .filtered, syncSequence: 0))
            nextID += 1
        }
        if card % 97 == 0 {
            records.append(
                AnkiReviewRecord(
                    id: nextID, cardID: cardID,
                    answeredAtMilliseconds: start + baseDay * dayMs + 19 * 3_600_000,
                    previousInterval: nil, kind: .manual, syncSequence: 0))
            nextID += 1
        }
        if card % 101 == 0 {
            records.append(
                AnkiReviewRecord(
                    id: nextID, cardID: cardID,
                    answeredAtMilliseconds: start + baseDay * dayMs + 19 * 3_600_000 + 60_000,
                    interval: AnkiReviewInterval(value: 5, unit: .days), previousInterval: nil,
                    kind: .rescheduled, syncSequence: 0))
            nextID += 1
        }
    }
    records.append(contentsOf: duplicates)
    return records
}

// Stable FNV-1a 64-bit identity over every analytic field of every record.
private func fixtureHash(_ records: [AnkiReviewRecord]) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    func mix(_ value: UInt64) {
        var v = value
        for _ in 0..<8 {
            hash ^= v & 0xFF
            hash &*= 0x0000_0100_0000_01B3
            v >>= 8
        }
    }
    func mixOptional<T>(_ value: T?, _ encode: (T) -> UInt64) {
        if let value {
            mix(1)
            mix(encode(value))
        } else {
            mix(0)
        }
    }
    func mixString(_ value: String) {
        let bytes = Array(value.utf8)
        mix(UInt64(bytes.count))
        for byte in bytes { mix(UInt64(byte)) }
    }
    for r in records {
        mix(UInt64(bitPattern: r.id))
        mix(UInt64(bitPattern: r.cardID))
        mixOptional(r.answeredAtMilliseconds) { UInt64(bitPattern: $0) }
        mixOptional(r.rating) { UInt64($0.rawValue.utf8.first ?? 0) }
        mixOptional(r.interval) { UInt64(bitPattern: $0.value) ^ (UInt64($0.unit == .days ? 1 : 2) << 56) }
        mixOptional(r.previousInterval) { UInt64(bitPattern: $0.value) ^ (UInt64($0.unit == .days ? 1 : 2) << 56) }
        mixOptional(r.factorValue) { UInt64(bitPattern: $0) }
        mixOptional(r.elapsedMilliseconds) { UInt64(bitPattern: $0) }
        mixOptional(r.kind) { value in
            mixString(value.rawValue)
            return 1
        }
        mixOptional(r.syncSequence) { UInt64(bitPattern: $0) }
    }
    return hash
}

func hex(_ value: UInt64) -> String {
    String(format: "%016llx", value)
}

let records = makeSynthetic7000CardHistory()
let window = AnkiRecallWindow(
    startMilliseconds: 1_767_225_600_000, endMilliseconds: 1_798_761_600_000)!
let boundary = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "UTC")!
let cards = Set(Int64(1)...Int64(7000))

print("algorithm=\(ankiObservedRecallAlgorithmVersion)")
print("fixture_seed=0x5EEDA11CE002")
print("record_count=\(records.count)")
print("unique_review_ids=\(Set(records.map { $0.id }).count)")
print("distinct_cards=\(Set(records.map { $0.cardID }).count)")
print("fixture_fnv1a64=\(hex(fixtureHash(records)))")

// Warm up (also gives a correctness check of the fixture invariant).
let warm = aggregateAnkiObservedRecall(
    records: records, window: window, dayBoundary: boundary, currentCardIDs: cards)
print("first_per_day_events=\(warm.firstPerCardPerDay.all.denominator)")
print("first_per_day_passes=\(warm.firstPerCardPerDay.all.numerator)")
print("first_per_day_cards=\(warm.firstPerCardPerDay.all.uniqueCardCount)")
print("compat_events=\(warm.anki2611RetentionGraph.all.denominator)")
print("lapses=\(warm.lapses.eventCount)")
print("exact_duplicates_suppressed=\(warm.diagnostics.exactDuplicateRecordsSuppressed)")

for run in 1...3 {
    let clock = ContinuousClock()
    let start = clock.now
    let report = aggregateAnkiObservedRecall(
        records: records, window: window, dayBoundary: boundary, currentCardIDs: cards)
    let duration = start.duration(to: clock.now)
    let ms = Double(duration.components.seconds) * 1000
        + Double(duration.components.attoseconds) / 1e15
    print(String(format: "run_%d_wall_ms=%.3f", run, ms))
    if report != warm {
        print("ERROR: nondeterministic result")
        exit(1)
    }
}
