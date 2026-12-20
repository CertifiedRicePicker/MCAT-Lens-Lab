import Foundation
import LensCore

// Synthetic 7,000-card wire fixture mirroring
// prototype/Tests/LensCoreTests/AnkiReviewHistoryTests.swift: 28,000 review
// records across 28 pages of 1,000 records. No live transport is used.

private func civilDate(daysSinceEpoch: Int64) -> (Int, Int, Int) {
    let z = daysSinceEpoch + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp + (mp < 10 ? 3 : -9)
    return (Int(y + (m <= 2 ? 1 : 0)), Int(m), Int(d))
}

private func timestampText(_ milliseconds: Int64) -> String {
    let msPerDay: Int64 = 86_400_000
    let days = milliseconds / msPerDay
    let msOfDay = milliseconds - days * msPerDay
    let (year, month, day) = civilDate(daysSinceEpoch: days)
    let hour = msOfDay / 3_600_000
    let minute = (msOfDay % 3_600_000) / 60_000
    let second = (msOfDay % 60_000) / 1_000
    let milli = msOfDay % 1_000
    return String(
        format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
        year, month, day, hour, minute, second, milli)
}

private struct Fixture {
    let pages: [String]
    let fnv1a64: UInt64
}

private func mixHash(_ hash: inout UInt64, _ byte: UInt8) {
    hash ^= UInt64(byte)
    hash &*= 0x0000_0100_0000_01B3
}

private func makeFixture() -> Fixture {
    let cardCount = 7000
    let pageSize = 1000
    let pageCount = 28
    let ratings = ["again", "hard", "good", "easy"]
    var pages: [String] = []
    pages.reserveCapacity(pageCount)
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    var index = 0
    for page in 0..<pageCount {
        var items: [String] = []
        items.reserveCapacity(pageSize)
        for _ in 0..<pageSize {
            let day = index / cardCount
            let card = index % cardCount + 1
            let id = Int64(day) * 86_400_000 + 36_000_000 + Int64(card) * 10
            let rating = ratings[(card + day) % 4]
            let previousValue: Int64
            let previousUnit: String
            switch day {
            case 0:
                previousValue = 25
                previousUnit = "days"
            case 1:
                previousValue = 5
                previousUnit = "days"
            case 2:
                previousValue = 86_400
                previousUnit = "seconds"
            default:
                previousValue = 21
                previousUnit = "days"
            }
            let elapsed = 1000 + Int64(card % 100) * 10
            let record = "{\"id\":\"\(id)\",\"cardId\":\"\(card)\","
                + "\"answeredAt\":\"\(timestampText(id))\",\"rating\":\"\(rating)\","
                + "\"interval\":{\"value\":\(day + 1),\"unit\":\"days\"},"
                + "\"previousInterval\":{\"value\":\(previousValue),\"unit\":\"\(previousUnit)\"},"
                + "\"factor\":{\"encoding\":\"unknown\",\"value\":2500},"
                + "\"elapsedMs\":\(elapsed),\"kind\":\"review\",\"syncSequence\":0}"
            for byte in record.utf8 {
                mixHash(&hash, byte)
            }
            items.append(record)
            index += 1
        }
        let cursor = page + 1 < pageCount ? "\"cursor-\(page + 1)\"" : "null"
        pages.append("{\"items\":[\(items.joined(separator: ","))],\"nextCursor\":\(cursor)}")
    }
    return Fixture(pages: pages, fnv1a64: hash)
}

private final class SyntheticTransport: @unchecked Sendable {
    private let lock = NSLock()
    private let pages: [String]
    private var nextPage = 0

    init(pages: [String]) {
        self.pages = pages
    }

    private func envelope(id: Int, result: String) -> Data {
        Data("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(result)}".utf8)
    }

    private func nextReply(id: Int, method: String) -> Data {
        lock.lock()
        defer { lock.unlock() }
        if method == "collection.get" {
            return envelope(
                id: id,
                result: "{\"profile\":\"Main\",\"session\":\"sess-A\",\"scheduler\":\"sm2\"}")
        }
        guard method == "reviews.list", nextPage < pages.count else {
            return Data("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":-32603,\"message\":\"fixture exhausted\"}}".utf8)
        }
        let result = pages[nextPage]
        nextPage += 1
        return envelope(id: id, result: result)
    }

    func send(_ body: Data) async throws -> Data {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let method = object["method"] as? String ?? ""
        let id = object["id"] as? Int ?? -1
        return nextReply(id: id, method: method)
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000
        + Double(duration.components.attoseconds) / 1e15
}

private func formatMilliseconds(_ value: Double) -> String {
    String(format: "%.3f", value)
}

@main
struct ReviewHistoryBench {
    static func main() async throws {
        let clock = ContinuousClock()

        let generationStart = clock.now
        let fixture = makeFixture()
        let generationMs = milliseconds(generationStart.duration(to: clock.now))

        let window = AnkiRecallWindow(
            startMilliseconds: 0, endMilliseconds: 10 * 86_400_000)!
        let boundary = AnkiDayBoundary(rolloverHour: 0, timeZoneIdentifier: "UTC")!
        let policy = AnkiReviewHistoryPolicy.standard

        print("algorithm=\(ankiObservedRecallAlgorithmVersion)")
        print("fixture_cards=7000")
        print("fixture_records=28000")
        print("fixture_pages=\(fixture.pages.count)")
        print("fixture_fnv1a64=\(String(format: "%016llx", fixture.fnv1a64))")
        print("fixture_generation_wall_ms=\(formatMilliseconds(generationMs))")

        func retrieve() async throws -> AnkiReviewHistoryResult {
            let server = SyntheticTransport(pages: fixture.pages)
            return try await retrieveAnkiReviewHistory(
                window: window,
                dayBoundary: boundary,
                policy: policy,
                transport: { body in try await server.send(body) })
        }

        let warmStart = clock.now
        let warm = try await retrieve()
        let warmMs = milliseconds(warmStart.duration(to: clock.now))
        print("warmup_retrieve_wall_ms=\(formatMilliseconds(warmMs))")
        print("status=\(warm.status == .complete ? "complete" : "incomplete")")
        print("pages_fetched=\(warm.diagnostics.pagesFetched)")
        print("records_received=\(warm.diagnostics.recordsReceived)")
        print("unique_review_ids=\(warm.diagnostics.uniqueReviewIDs)")
        print("first_per_day_events=\(warm.report.firstPerCardPerDay.all.denominator)")
        print("first_per_day_passes=\(warm.report.firstPerCardPerDay.all.numerator)")
        print("first_per_day_cards=\(warm.report.firstPerCardPerDay.all.uniqueCardCount)")
        print("first_per_day_mature_events=\(warm.report.firstPerCardPerDay.mature.denominator)")
        print("first_per_day_young_events=\(warm.report.firstPerCardPerDay.young.denominator)")
        print("compat_events=\(warm.report.anki2611RetentionGraph.all.denominator)")
        print("lapses=\(warm.report.lapses.eventCount)")

        for run in 1...3 {
            let retrieveStart = clock.now
            let result = try await retrieve()
            let retrieveMs = milliseconds(retrieveStart.duration(to: clock.now))
            guard result.report == warm.report, result.records == warm.records else {
                print("ERROR: nondeterministic retrieval")
                exit(1)
            }
            print("retrieve_run_\(run)_wall_ms=\(formatMilliseconds(retrieveMs))")

            let aggregateStart = clock.now
            let report = aggregateAnkiObservedRecall(
                records: result.records, window: window, dayBoundary: boundary)
            let aggregateMs = milliseconds(aggregateStart.duration(to: clock.now))
            guard report == warm.report else {
                print("ERROR: aggregation mismatch")
                exit(1)
            }
            print("aggregation_only_run_\(run)_wall_ms=\(formatMilliseconds(aggregateMs))")
            let derivedDecodeMs = max(0, retrieveMs - aggregateMs)
            print("derived_decode_pagination_estimate_run_\(run)_ms=\(formatMilliseconds(derivedDecodeMs))")
        }
    }
}
