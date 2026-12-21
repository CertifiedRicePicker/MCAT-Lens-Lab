import Foundation
import Testing

@testable import LensCore

struct AnkiSnapshotTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func snapshotSummaryAndErrorsDoNotExposeRawDiagnostics() throws {
        let snapshot = try assemble(fake())
        let snapshotText = String(describing: snapshot)
        #expect(!snapshotText.contains("Main"))
        #expect(!snapshotText.contains("sess-A"))
        #expect(String(reflecting: snapshot) == snapshotText)

        let raw = "raw-upstream-message-sess-A-profile-Main"
        let error = AnkiSnapshotError.apiError(code: 500, message: raw)
        #expect(error.localizedDescription.contains("code 500"))
        #expect(!error.localizedDescription.contains(raw))
        #expect(!String(describing: error).contains(raw))
        #expect(!String(reflecting: error).contains(raw))
        #expect(String(describing: error) == error.localizedDescription)
        #expect(!error.requiresCollectionIdentityInvalidation)
    }

    private let describeOK = #"{"apiMajor":1,"ankiVersion":"25.02.7","schema":{"version":1},"methods":[{"name":"api.describe","available":true,"reason":null},{"name":"collection.get","available":true,"reason":null},{"name":"decks.list","available":true,"reason":null},{"name":"decks.getCounts","available":true,"reason":null}],"limits":{"maxBatch":100}}"#
    private let collectionOK = #"{"profile":"Main","session":"sess-A","scheduler":"fsrs"}"#
    private let decksOK = #"[{"id":"1001","name":"Biochemistry","kind":"normal"},{"id":"1002","name":"Biochemistry::Enzymes","kind":"normal"},{"id":"1003","name":"Filtered","kind":"filtered"}]"#
    private let countsOK = #"{"deckId":"1001","new":5,"learning":2,"review":11,"total":18}"#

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

    private func assembleAsync(_ fake: FakeAnki, deckID: String = "1001") async throws -> AnkiSnapshot {
        try await assembleAnkiSnapshotAsync(deckID: deckID, retrievedAt: t0, transport: { data in
            try fake.respond(to: data)
        })
    }

    private func thrownError(_ body: () throws -> AnkiSnapshot) -> AnkiSnapshotError? {
        do { _ = try body(); return nil } catch { return error as? AnkiSnapshotError }
    }

    private func countsJSON(
        new: String, learning: String, review: String, total: String, deckId: String = "1001"
    ) -> String {
        #"{"deckId":"\#(deckId)","new":\#(new),"learning":\#(learning),"review":\#(review),"total":\#(total)}"#
    }

    private func describeWithMethods(_ methods: String) -> String {
        #"{"apiMajor":1,"ankiVersion":"25.02.7","schema":{},"methods":[\#(methods)],"limits":{}}"#
    }

    private func describeWith(
        schema: String = "{}", limits: String = "{}", ankiVersion: String = "25.02.7"
    ) -> String {
        #"{"apiMajor":1,"ankiVersion":"\#(ankiVersion)","schema":\#(schema),"methods":[\#(allMethodsAvailable)],"limits":\#(limits)}"#
    }

    private let allMethodsAvailable = #"{"name":"api.describe","available":true},{"name":"collection.get","available":true},{"name":"decks.list","available":true},{"name":"decks.getCounts","available":true}"#

    @Test func validSnapshotKeepsIdentityCountsAndFreshness() throws {
        let snap = try assemble(fake())
        #expect(snap.profile == "Main")
        #expect(snap.session == "sess-A")
        #expect(snap.scheduler == .fsrs)
        #expect(snap.deckID == AnkiEntityID("1001"))
        #expect(snap.deckName == "Biochemistry")
        #expect(snap.counts == AnkiDeckCounts(new: 5, learning: 2, review: 11, total: 18))
        #expect(snap.age(at: t0.addingTimeInterval(60)) == 60)
    }

    @Test func requestsAreSessionBoundAndUseSequentialIDs() throws {
        let f = fake()
        _ = try assemble(f)
        #expect(f.requests.count == 5)
        struct Sent: Decodable {
            struct Params: Decodable {
                struct Deck: Decodable { let id: String }
                let deck: Deck?
                let includeChildren: Bool?
                let session: String?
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
        #expect(sent[1].params?.session == nil)
        #expect(!String(decoding: f.requests[1], as: UTF8.self).contains("session"))
        #expect(sent[2].params?.session == "sess-A")
        let counts = try #require(sent[3].params)
        #expect(counts.deck?.id == "1001")
        #expect(counts.includeChildren == true)
        #expect(counts.session == "sess-A")
        #expect(sent[4].params?.session == "sess-A")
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

    @Test func independentlyValidCountsArePreservedWithoutCrossFieldSumCheck() throws {
        let f = fake(counts: countsJSON(new: "10", learning: "10", review: "10", total: "18"))
        #expect(try assemble(f).counts == AnkiDeckCounts(new: 10, learning: 10, review: 10, total: 18))
    }

    @Test func missingCountFieldIsMalformed() {
        let f = fake(counts: #"{"deckId":"1001","new":5,"review":11,"total":18}"#)
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksGetCounts))
    }

    @Test func missingReturnedDeckIDIsMalformed() {
        let f = fake(counts: #"{"new":5,"learning":2,"review":11,"total":18}"#)
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksGetCounts))
    }

    @Test func returnedDeckIDMustMatchRequestedDeck() {
        let f = fake(counts: countsJSON(new: "5", learning: "2", review: "11", total: "18", deckId: "1002"))
        #expect(thrownError { try assemble(f) } == .deckIDMismatch(expected: "1001", actual: "1002"))
    }

    @Test func missingDescribeVersionIsMalformed() {
        let f = fake(describe: #"{"ankiVersion":"25.02.7","schema":{},"methods":[\#(allMethodsAvailable)],"limits":{}}"#)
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

    @Test func invalidDeckIDsAreRejectedBeforeAnyCall() {
        for raw in ["", "0", "-1", "+1", "007", " 1001", "1001 ", "abc", "1.0", "9223372036854775808"] {
            let f = fake()
            #expect(thrownError { try assemble(f, deckID: raw) } == .invalidDeckID, "\(raw)")
            #expect(f.requests.isEmpty)
        }
    }

    @Test func int64BoundaryDeckIDIsAccepted() {
        #expect(AnkiEntityID("9223372036854775807")?.rawValue == "9223372036854775807")
    }

    @Test func listedDeckWithInvalidIDIsMalformed() {
        let f = fake(decks: #"[{"id":"0","name":"Bad","kind":"normal"},{"id":"1001","name":"Biochemistry","kind":"normal"}]"#)
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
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

    @Test func absentCapabilityIsRejected() {
        let f = fake(describe: describeWithMethods(#"{"name":"api.describe","available":true},{"name":"collection.get","available":true},{"name":"decks.list","available":true}"#))
        #expect(thrownError { try assemble(f) } == .missingCapability("decks.getCounts"))
    }

    @Test func unavailableCapabilityIsRejectedEvenWhenListed() {
        let f = fake(describe: describeWithMethods(#"{"name":"api.describe","available":true},{"name":"collection.get","available":true},{"name":"decks.list","available":false,"reason":"disabled"},{"name":"decks.getCounts","available":true}"#))
        #expect(thrownError { try assemble(f) } == .missingCapability("decks.list"))
    }

    @Test func duplicateOrContradictoryRequiredCapabilityIsMalformed() throws {
        let others = #"{"name":"api.describe","available":true},{"name":"collection.get","available":true},{"name":"decks.getCounts","available":true}"#
        let cases = [
            #"{"name":"decks.list","available":true},{"name":"decks.list","available":false,"reason":"disabled"}"#,
            #"{"name":"decks.list","available":false,"reason":"disabled"},{"name":"decks.list","available":true}"#,
            #"{"name":"decks.list","available":true},{"name":"decks.list","available":true}"#,
            #"{"name":"decks.list","available":false},{"name":"decks.list","available":false}"#,
        ]
        for pair in cases {
            let f = fake(describe: describeWithMethods("\(others),\(pair)"))
            #expect(thrownError { try assemble(f) } == .malformedResponse(.apiDescribe))
        }
        let nonRequiredDup = fake(describe: describeWithMethods(
            #"\#(allMethodsAvailable),{"name":"extra.method","available":true},{"name":"extra.method","available":false}"#))
        #expect(try assemble(nonRequiredDup).deckName == "Biochemistry")
    }

    @Test func unsupportedAPIMajorVersionIsRejected() {
        let f = fake(describe: #"{"apiMajor":2,"ankiVersion":"26.0","schema":{},"methods":[\#(allMethodsAvailable)],"limits":{}}"#)
        #expect(thrownError { try assemble(f) } == .unsupportedAPIVersion(2))
    }

    @Test func unsupportedSchedulerIsRejected() {
        let f = fake(collection: #"{"profile":"Main","session":"sess-A","scheduler":"v3"}"#)
        #expect(thrownError { try assemble(f) } == .unsupportedScheduler("v3"))
    }

    @Test func emptySessionIsMalformed() {
        let f = fake(collection: #"{"profile":"Main","session":"","scheduler":"sm2"}"#)
        #expect(thrownError { try assemble(f) } == .malformedResponse(.collectionGet))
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

    @Test func staleSessionIsRejected() {
        let f = fake()
        f.collectionResults = [collectionOK, #"{"profile":"Main","session":"sess-B","scheduler":"fsrs"}"#]
        #expect(thrownError { try assemble(f) } == .staleSession)
    }

    @Test func reservedStaleSessionRPCErrorMapsAcrossSnapshotMethods() {
        let rawMarker = "raw-stale-session-message-sess-A-profile-Main"
        let cases: [(name: String, matches: (AnkiMethod, Int) -> Bool)] = [
            ("decks.list", { method, _ in method == .decksList }),
            ("decks.getCounts", { method, _ in method == .decksGetCounts }),
            ("final collection.get", { method, id in method == .collectionGet && id == 5 }),
        ]
        for entry in cases {
            let f = fake()
            f.override = { method, id in
                entry.matches(method, id)
                    ? #"{"jsonrpc":"2.0","id":\#(id),"error":{"code":1005,"message":"\#(rawMarker)","data":{"type":"staleSession"}}}"#
                    : nil
            }
            let error = thrownError { try assemble(f) }
            #expect(error == .staleSession, "\(entry.name)")
            #expect(error?.requiresCollectionIdentityInvalidation == true, "\(entry.name)")
            #expect(error?.localizedDescription.contains(rawMarker) == false, "\(entry.name)")
        }
    }

    @Test func asyncAssemblyMapsReservedStaleSessionRPCError() async {
        let f = fake()
        f.override = { method, id in
            method == .decksGetCounts
                ? #"{"jsonrpc":"2.0","id":\#(id),"error":{"code":1005,"message":"raw-async-stale-session"}}"#
                : nil
        }
        do {
            _ = try await assembleAsync(f)
            Issue.record("Expected staleSession RPC error to be rejected")
        } catch {
            #expect(error as? AnkiSnapshotError == .staleSession)
            #expect((error as? AnkiSnapshotError)?.requiresCollectionIdentityInvalidation == true)
            #expect(error.localizedDescription.contains("raw-async-stale-session") == false)
        }
    }

    @Test func changedProfileDuringAssemblyIsRejected() {
        let f = fake()
        f.collectionResults = [collectionOK, #"{"profile":"Other","session":"sess-A","scheduler":"fsrs"}"#]
        let error = thrownError { try assemble(f) }
        #expect(error == .collectionChanged)
        #expect(error?.requiresCollectionIdentityInvalidation == true)
    }

    @Test func changedSchedulerDuringAssemblyIsRejected() {
        let f = fake()
        f.collectionResults = [collectionOK, #"{"profile":"Main","session":"sess-A","scheduler":"sm2"}"#]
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

    @Test func opaqueSchemaAndLimitsMustBeJSONObjects() {
        for value in ["[]", "1", "true", "\"x\"", "null"] {
            let schema = fake(describe: describeWith(schema: value))
            #expect(thrownError { try assemble(schema) } == .malformedResponse(.apiDescribe), "schema \(value)")
            let limits = fake(describe: describeWith(limits: value))
            #expect(thrownError { try assemble(limits) } == .malformedResponse(.apiDescribe), "limits \(value)")
        }
    }

    @Test func opaqueObjectsAcceptAnyNestedContent() throws {
        let f = fake(describe: describeWith(schema: #"{"nested":[1,{"x":null}],"flag":true}"#, limits: #"{}"#))
        #expect(try assemble(f).deckName == "Biochemistry")
    }

    @Test func explicitNullResultIsMalformed() {
        let f = fake()
        f.override = { method, id in method == .decksList ? #"{"jsonrpc":"2.0","id":\#(id),"result":null}"# : nil }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
    }

    @Test func explicitNullErrorWithResultIsMalformed() {
        let f = fake()
        f.override = { method, id in
            method == .decksList ? #"{"jsonrpc":"2.0","id":\#(id),"result":\#(self.decksOK),"error":null}"# : nil
        }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
    }

    @Test func explicitNullErrorWithoutResultIsMalformed() {
        let f = fake()
        f.override = { method, id in method == .decksList ? #"{"jsonrpc":"2.0","id":\#(id),"error":null}"# : nil }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
    }

    @Test func nullResultWithErrorObjectIsMalformed() {
        let f = fake()
        f.override = { method, id in
            method == .decksList
                ? #"{"jsonrpc":"2.0","id":\#(id),"result":null,"error":{"code":-32000,"message":"x"}}"#
                : nil
        }
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
    }

    @Test func selectedDeckWithEmptyNameIsMalformed() {
        let f = fake(decks: #"[{"id":"1001","name":"","kind":"normal"}]"#)
        #expect(thrownError { try assemble(f) } == .malformedResponse(.decksList))
    }

    @Test func emptyNameOfUnselectedDeckIsNotConsumed() throws {
        let f = fake(decks: #"[{"id":"1001","name":"Biochemistry","kind":"normal"},{"id":"1002","name":"","kind":"normal"}]"#)
        #expect(try assemble(f).deckName == "Biochemistry")
    }

    @Test func emptyAnkiVersionIsMalformed() {
        let f = fake(describe: describeWith(ankiVersion: ""))
        #expect(thrownError { try assemble(f) } == .malformedResponse(.apiDescribe))
    }

    @Test func onlyCandidateMethodsAreRepresentable() {
        #expect(Set(AnkiMethod.allCases.map(\.rawValue)) == ["api.describe", "collection.get", "decks.list", "decks.getCounts"])
        for legacy in ["deckNames", "deckNamesAndIds", "getDeckStats", "version", "decks.create"] {
            #expect(AnkiMethod(rawValue: legacy) == nil)
        }
    }
}
