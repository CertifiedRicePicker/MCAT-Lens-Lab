import Foundation
import LensCore

// Synthetic scale benchmark using the same 4-study-day wire fixture algorithm as
// docs/evidence/anki-03/bench. No live transport or Anki data is used.
// Defaults reproduce the retained 7,000-card / 28,000-record workload.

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
    let cardCount: Int
    let pages: [String]
    let pageBytes: [Int]
    let fnv1a64: UInt64
}

private func mixHash(_ hash: inout UInt64, _ byte: UInt8) {
    hash ^= UInt64(byte)
    hash &*= 0x0000_0100_0000_01B3
}

private func makeFixture(cardCount: Int) -> Fixture {
    precondition(cardCount > 0 && (cardCount * 4) % 1000 == 0, "card count must make whole 1000-record pages")
    let pageSize = 1000
    let pageCount = cardCount * 4 / pageSize
    let ratings = ["again", "hard", "good", "easy"]
    var pages: [String] = []
    pages.reserveCapacity(pageCount)
    var pageBytes: [Int] = []
    pageBytes.reserveCapacity(pageCount)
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
        let pageText = "{\"items\":[\(items.joined(separator: ","))],\"nextCursor\":\(cursor)}"
        pages.append(pageText)
        pageBytes.append(pageText.utf8.count)
    }
    return Fixture(cardCount: cardCount, pages: pages, pageBytes: pageBytes, fnv1a64: hash)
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

private func parsePositiveInt(_ args: [String], flag: String, default defaultValue: Int) -> Int {
    guard let index = args.firstIndex(of: flag), index + 1 < args.count,
          let value = Int(args[index + 1]), value > 0
    else { return defaultValue }
    return value
}

@main
struct ReviewHistoryScaleBench {
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let cardCount = parsePositiveInt(args, flag: "--cards", default: 7000)
        let runs = parsePositiveInt(args, flag: "--runs", default: 3)
        let clock = ContinuousClock()

        let generationStart = clock.now
        let fixture = makeFixture(cardCount: cardCount)
        let generationMs = milliseconds(generationStart.duration(to: clock.now))

        let window = AnkiRecallWindow(
            startMilliseconds: 0, endMilliseconds: 10 * 86_400_000)!
        let boundary = AnkiDayBoundary(rolloverHour: 0, timeZoneIdentifier: "UTC")!
        let policy = AnkiReviewHistoryPolicy.standard

        print("algorithm=\(ankiObservedRecallAlgorithmVersion)")
        print("policy_page_size=\(policy.pageSize)")
        print("policy_max_pages=\(policy.maxPages)")
        print("policy_max_records=\(policy.maxRecords)")
        print("policy_max_response_bytes=\(policy.maxResponseBytes)")
        print("policy_max_elapsed_ms=\(milliseconds(policy.maxElapsed))")
        print("fixture_cards=\(fixture.cardCount)")
        print("fixture_records=\(fixture.cardCount * 4)")
        print("fixture_pages=\(fixture.pages.count)")
        print("fixture_page_bytes_min=\(fixture.pageBytes.min()!)")
        print("fixture_page_bytes_max=\(fixture.pageBytes.max()!)")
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

        for run in 1...runs {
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
