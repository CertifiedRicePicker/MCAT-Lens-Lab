import Foundation
import Testing

@testable import LensCore

struct AnkiSnapshotTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private let describeOK = #"{"apiVersion":1,"methods":["api.describe","collection.get","decks.list","decks.getCounts"]}"#
    private let collectionOK = #"{"collectionId":"col-1","session":"sess-A","scheduler":"v3"}"#
    private let decksOK = #"[{"id":"1001","name":"Biochemistry","kind":"normal"},{"id":"1002","name":"Biochemistry::Enzymes","kind":"normal"},{"id":"1003","name":"Filtered","kind":"filtered"}]"#
    private let countsOK = #"{"new":5,"learning":2,"review":11,"total":18}"#

    // Fabricated Anki stand-in. Each response echoes the request id unless overridden.
    private final class FakeAnki: @unchecked Sendable {
        var describe: String
        var collectionResults: [String]
        var decks: String
        var counts: String
        var override: ((AnkiMethod, Int) -> String?)?
        private(set) var requests: [Data] = []
        private var collectionCalls = 0

        init(describe: String, collection: String, decks: String, counts: String) {
            self.describe = describe
            self.collectionResults = [collection]
            self.decks = decks
            self.counts = counts
        }

        var transport: AnkiTransport { { [self] data in try self.respond(to: data) } }

        private struct Sent: Decodable {
            let id: Int
            let method: String
        }

        func respond(to data: Data) throws -> Data {
            requests.append(data)
            let sent = try JSONDecoder().decode(Sent.self, from: data)
            guard let method = AnkiMethod(rawValue: sent.method) else { throw FakeError.unknownMethod }
            if let raw = override?(method, sent.id) { return Data(raw.utf8) }
            let result: String
            switch method {
            case .apiDescribe: result = describe
            case .collectionGet:
                result = collectionResults[min(collectionCalls, collectionResults.count - 1)]
                collectionCalls += 1
            case .decksList: result = decks
            case .decksGetCounts: result = counts
            }
            return Data(#"{"jsonrpc":"2.0","id":\#(sent.id),"result":\#(result)}"#.utf8)
        }
    }

    private enum FakeError: Error { case unknownMethod, offline }

    private func fake(
        describe: String? = nil, collection: String? = nil, decks: String? = nil, counts: String? = nil
    ) -> FakeAnki {
        FakeAnki(
            describe: describe ?? describeOK, collection: collection ?? collectionOK,
            decks: decks ?? decksOK, counts: counts ?? countsOK)
    }

    private func assemble(_ fake: FakeAnki, deckID: String = "1001") throws -> AnkiSnapshot {
        try assembleAnkiSnapshot(deckID: deckID, retrievedAt: t0, transport: fake.transport)
    }

    private func thrownError(_ body: () throws -> AnkiSnapshot) -> AnkiSnapshotError? {
        do { _ = try body(); return nil } catch { return error as? AnkiSnapshotError }
    }

    private func countsJSON(new: String, learning: String, review: String, total: String) -> String {
        #"{"new":\#(new),"learning":\#(learning),"review":\#(review),"total":\#(total)}"#
    }

    @Test func validSnapshotKeepsIdentityCountsAndFreshness() throws {
        let f = fake()
        let snap = try assemble(f)
        #expect(snap.collectionID == "col-1")
        #expect(snap.session == "sess-A")
        #expect(snap.scheduler == .v3)
        #expect(snap.deckID == "1001")
        #expect(snap.deckName == "Biochemistry")
        #expect(snap.counts == AnkiDeckCounts(new: 5, learning: 2, review: 11, total: 18))
        #expect(snap.age(at: t0.addingTimeInterval(60)) == 60)
    }

    @Test func requestsUseDocumentedMethodsSequentialIDsAndExplicitChildren() throws {
        let f = fake()
        _ = try assemble(f)
        #expect(f.requests.count == 5)
        struct Sent: Decodable {
            struct Params: Decodable {
                struct Deck: Decodable { let id: String }
                let deck: Deck?
                let includeChildren: Bool?
            }
            let jsonrpc: String
            let id: Int
            let method: String
            let params: Params?
        }
        let sent = try f.requests.map { try JSONDecoder().decode(Sent.self, from: $0) }
        #expect(sent.map(\.method) == ["api.describe", "collection.get", "decks.list", "decks.getCounts", "collection.get"])
        #expect(sent.map(\.id) == [1, 2, 3, 4, 5])
        #expect(sent.allSatisfy { $0.jsonrpc == "2.0" })
        let counts = try #require(sent[3].params)
        #expect(counts.deck?.id == "1001")
        #expect(counts.includeChildren == true)
    }

    @Test func allZeroCountsAreValidAndDistinctFromMissing() throws {
        let f = fake(counts: countsJSON(new: "0", learning: "0", review: "0", total: "0"))
        let snap = try assemble(f)
        #expect(snap.counts == AnkiDeckCounts(new: 0, learning: 0, review: 0, total: 0))
    }

    @Test func zeroDueWithKnownTotalIsValid() throws {
        let f = fake(counts: countsJSON(new: "0", learning: "0", review: "0", total: "7"))
        #expect(try assemble(f).counts.total == 7)
    }

    @Test func missingCountFieldIsMalformed() {
        let f = fake(counts: #"{"new":5,"review":11,"total":18}"#)
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksGetCounts))
    }

    @Test func missingDescribeVersionIsMalformed() {
        let f = fake(describe: #"{"methods":["collection.get","decks.list","decks.getCounts"]}"#)
        #expect(thrownError { try assemble(f) } == .malformedResponse(.apiDescribe))
    }

    @Test func negativeCountIsRejected() {
        let f = fake(counts: countsJSON(new: "-1", learning: "0", review: "0", total: "0"))
        #expect(thrownError { try assemble(f) } == .negativeCount)
    }

    @Test func fractionalCountIsRejected() {
        let f = fake(counts: countsJSON(new: "1.5", learning: "0", review: "0", total: "5"))
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksGetCounts))
    }

    @Test func overflowingCountIsRejected() {
        let f = fake(counts: countsJSON(new: "0", learning: "0", review: "0", total: "9223372036854775808"))
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksGetCounts))
    }

    @Test func dueCountsExceedingTotalAreInconsistent() {
        let f = fake(counts: countsJSON(new: "10", learning: "10", review: "10", total: "18"))
        #expect(thrownError { try assemble(f) } == .inconsistentCounts)
    }

    @Test func dueSumOverflowIsInconsistent() {
        let f = fake(counts: countsJSON(new: "9223372036854775807", learning: "1", review: "0", total: "9223372036854775807"))
        #expect(thrownError { try assemble(f) } == .inconsistentCounts)
    }

    @Test func emptyDeckIDIsRejectedBeforeAnyCall() {
        let f = fake()
        #expect(thrownError { try assemble(f, deckID: "") } == .invalidDeckID)
        #expect(f.requests.isEmpty)
    }

    @Test func unknownDeckIDIsMissing() {
        let f = fake()
        #expect(thrownError { try assemble(f, deckID: "9999") } == .missingDeck(id: "9999"))
    }

    @Test func missingDeckSkipsCountsRequest() {
        let f = fake()
        #expect(thrownError { try assemble(f, deckID: "9999") } == .missingDeck(id: "9999"))
        #expect(f.requests.count == 3)
    }

    @Test func filteredDeckIsRejected() {
        let f = fake()
        #expect(thrownError { try assemble(f, deckID: "1003") } == .nonNormalDeck(id: "1003"))
    }

    @Test func duplicateSelectedDeckIsRejected() {
        let f = fake(decks: #"[{"id":"1001","name":"A","kind":"normal"},{"id":"1001","name":"B","kind":"normal"}]"#)
        #expect(thrownError { try assemble(f) } == .duplicateDeck(id: "1001"))
    }

    @Test func missingCapabilityIsRejected() {
        let f = fake(describe: #"{"apiVersion":1,"methods":["api.describe","collection.get","decks.list"]}"#)
        #expect(thrownError { try assemble(f) } == .missingCapability("decks.getCounts"))
    }

    @Test func unsupportedAPIMajorVersionIsRejected() {
        let f = fake(describe: #"{"apiVersion":2,"methods":["api.describe","collection.get","decks.list","decks.getCounts"]}"#)
        #expect(thrownError { try assemble(f) } == .unsupportedAPIVersion(2))
    }

    @Test func unsupportedSchedulerIsRejected() {
        let f = fake(collection: #"{"collectionId":"col-1","session":"sess-A","scheduler":"v9"}"#)
        #expect(thrownError { try assemble(f) } == .unsupportedScheduler("v9"))
    }

    @Test func mismatchedResponseIDIsRejected() {
        let f = fake()
        f.override = { method, _ in
            method == .decksGetCounts ? #"{"jsonrpc":"2.0","id":99,"result":\#(self.countsOK)}"# : nil
        }
        #expect(thrownError { try assemble(f) } == .responseIDMismatch(expected: 4, actual: 99))
    }

    @Test func apiErrorIsSurfaced() {
        let f = fake()
        f.override = { method, id in
            method == .decksList
                ? #"{"jsonrpc":"2.0","id":\#(id),"error":{"code":-32000,"message":"collection unavailable"}}"#
                : nil
        }
        #expect(thrownError { try assemble(f) } == .apiError(code: -32000, message: "collection unavailable"))
    }

    @Test func changedSessionDuringAssemblyIsRejected() {
        let f = fake()
        f.collectionResults = [collectionOK, #"{"collectionId":"col-1","session":"sess-B","scheduler":"v3"}"#]
        #expect(thrownError { try assemble(f) } == .collectionChanged)
    }

    @Test func changedCollectionDuringAssemblyIsRejected() {
        let f = fake()
        f.collectionResults = [collectionOK, #"{"collectionId":"col-2","session":"sess-A","scheduler":"v3"}"#]
        #expect(thrownError { try assemble(f) } == .collectionChanged)
    }

    @Test func nonJSONResponseIsMalformed() {
        let f = fake()
        f.override = { method, _ in method == .decksList ? "not json" : nil }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
    }

    @Test func wrongJSONRPCVersionIsMalformed() {
        let f = fake()
        f.override = { method, id in method == .apiDescribe ? #"{"jsonrpc":"1.0","id":\#(id),"result":\#(self.describeOK)}"# : nil }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.apiDescribe))
    }

    @Test func resultAndErrorTogetherAreMalformed() {
        let f = fake()
        f.override = { method, id in
            method == .decksGetCounts
                ? #"{"jsonrpc":"2.0","id":\#(id),"result":\#(self.countsOK),"error":{"code":1,"message":"x"}}"#
                : nil
        }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksGetCounts))
    }

    @Test func neitherResultNorErrorIsMalformed() {
        let f = fake()
        f.override = { method, id in method == .decksList ? #"{"jsonrpc":"2.0","id":\#(id)}"# : nil }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
    }

    @Test func transportFailurePropagatesUnchanged() {
        let transport: AnkiTransport = { _ in throw FakeError.offline }
        #expect(throws: FakeError.self) {
            try assembleAnkiSnapshot(deckID: "1001", retrievedAt: t0, transport: transport)
        }
    }

    @Test func onlyCandidateMethodsAreRepresentable() {
        #expect(Set(AnkiMethod.allCases.map(\.rawValue)) == ["api.describe", "collection.get", "decks.list", "decks.getCounts"])
        for legacy in ["deckNames", "deckNamesAndIds", "getDeckStats", "version", "decks.create"] {
            #expect(AnkiMethod(rawValue: legacy) == nil)
        }
    }
}
