import Foundation
import Testing
@testable import OpenVoice

@MainActor
struct ModelListingTests {
    private let base = URL(string: "https://api.example.com")!

    /// The transport of these tests: each request waits until the test answers it, in any order.
    private actor Gate {
        private var waiting: [String: CheckedContinuation<[String], Error>] = [:]
        private var watchers: [String: CheckedContinuation<Void, Never>] = [:]
        private(set) var entered = 0

        func enter(_ key: String) async throws -> [String] {
            entered += 1
            return try await withCheckedThrowingContinuation { continuation in
                waiting[key] = continuation
                watchers.removeValue(forKey: key)?.resume()
            }
        }

        /// Ends once a request with `key` is waiting.
        func arrived(_ key: String) async {
            if waiting[key] != nil { return }
            await withCheckedContinuation { watchers[key] = $0 }
        }

        func answer(_ key: String, with models: [String]) {
            waiting.removeValue(forKey: key)?.resume(returning: models)
        }
    }

    /// The server or the key changed while a request was on its way: its answer is dropped, the newer list stays.
    @Test(.timeLimit(.minutes(1))) func aLateAnswerDoesNotReplaceTheNewerList() async {
        let gate = Gate()
        let listing = ModelListing()
        let transport: ModelListing.Transport = { _, key in try await gate.enter(key) }
        let old = Task { await listing.load(base: base, key: "old", transport: transport) }
        await gate.arrived("old")
        let new = Task { await listing.load(base: base, key: "new", transport: transport) }
        await gate.arrived("new")
        await gate.answer("new", with: ["new-model"])
        await new.value
        await gate.answer("old", with: ["old-model"])
        await old.value
        #expect(listing.models == ["new-model"] && !listing.loading)
    }

    @Test(.timeLimit(.minutes(1))) func anEditDropsTheListAndAnyAnswerStillOnItsWay() async {
        let gate = Gate()
        let listing = ModelListing()
        let transport: ModelListing.Transport = { _, key in try await gate.enter(key) }
        let request = Task { await listing.load(base: base, key: "key", transport: transport) }
        await gate.arrived("key")
        listing.invalidate()
        await gate.answer("key", with: ["stale"])
        await request.value
        #expect(listing.models == nil && listing.failure == nil && !listing.loading)
    }

    /// Leaving the server fields again, or closing and reopening the editor, doesn't ask the same connection twice.
    @Test(.timeLimit(.minutes(1))) func aConnectionIsAskedOnceUntilRefreshed() async {
        let gate = Gate()
        let listing = ModelListing()
        let transport: ModelListing.Transport = { _, key in try await gate.enter(key) }
        let first = Task { await listing.load(base: base, key: "key", transport: transport) }
        await gate.arrived("key")
        await listing.load(base: base, key: "key", transport: transport)
        await gate.answer("key", with: ["a"])
        await first.value
        await listing.load(base: base, key: "key", transport: transport)
        #expect(listing.models == ["a"])
        let again = Task { await listing.load(base: base, key: "key", refresh: true, transport: transport) }
        await gate.arrived("key")
        await gate.answer("key", with: ["a", "b"])
        await again.value
        #expect(listing.models == ["a", "b"])
        let entered = await gate.entered
        #expect(entered == 2)
    }

    @Test func aFailureShowsOnItsOwnAndClearsWithTheNextList() async {
        let listing = ModelListing()
        await listing.load(base: base, key: "", transport: { _, _ in throw CloudModels.Failure.authentication })
        #expect(listing.models == nil && listing.failure == .authentication)
        await listing.load(base: base, key: "", refresh: true, transport: { _, _ in ["a", "b"] })
        #expect(listing.models == ["a", "b"] && listing.failure == nil)
    }

    /// Typing narrows the rows to the models containing it, unless it is a listed ID: then every model is offered.
    @Test func theRowsFollowTheTypedText() {
        let models = (1...30).map { "m\($0)" }
        #expect(ModelListing.matching(models, typed: "").count == modelRowsLimit)
        // A listed ID, as picking a row leaves the field: every model stays offered, so another one can be picked.
        #expect(ModelListing.matching(models, typed: "m3") == Array(models.prefix(modelRowsLimit)))
        #expect(ModelListing.matching(models, typed: "m30") == Array(models.prefix(modelRowsLimit)))
        // Text that isn't a listed ID narrows to the models containing it, whatever its case, in the listed order.
        #expect(ModelListing.matching(models, typed: "M3") == ["m3", "m30"])
        #expect(ModelListing.matching(models, typed: "0") == ["m10", "m20", "m30"])
        #expect(ModelListing.matching(models, typed: "m").count == modelRowsLimit)
        #expect(ModelListing.matching(models, typed: "x").isEmpty)
    }
}
