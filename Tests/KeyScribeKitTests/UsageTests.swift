import Foundation
import Synchronization
import Testing
@testable import KeyScribeKit

private struct NamedEngine: SpeechEngine {
    let id: String
    var displayName: String { id }
    let supportsRecognitionBias = false
    func loadIfNeeded() async throws {}
    func transcribe(wavURL: URL, biasTerms: [String]) async throws -> String { "" }
    func evict() async {}
}

private final class Collected: UsageSink {
    let events = Mutex<[UsageEvent]>([])
    let gate: AsyncStream<Void>?

    init(gate: AsyncStream<Void>? = nil) { self.gate = gate }

    func record(_ event: UsageEvent) async {
        events.withLock { $0.append(event) }
        if let gate { for await _ in gate { break } }
    }
}

struct UsageTests {
    static let connection = Connection(id: "fast", name: "Fast", provider: .gemini, model: "flash", keyRef: "keyscribe.llm.fast")

    static func take(_ outcome: UsageTake.Outcome = .inserted) -> UsageTake {
        var mode = Mode.agentMode
        mode.id = "email"
        return UsageTake(
            id: UUID(), mode: mode, engine: NamedEngine(id: "parakeet"), outcome: outcome, audioSeconds: 2.5,
            stageMillis: [.transcribe: 120, .rewrite: 800],
            rewrite: .init(connection, result: .fellBack, redaction: true, issuedTokens: 2),
            insertion: .init(method: .paste, decision: .clipboardFallback(reason: .focusChanged)),
            agentDelivery: .queued, command: .started, stoppedAtLimit: true)
    }

    static var everyEvent: [UsageEvent] {
        let outcomes: [UsageTake.Outcome] = [.inserted, .copied, .localFallback, .noSpeech, .command, .answered, .cancelled(afterRelease: true)]
            + UsageFailure.allCases.map { .failed($0) }
        return outcomes.map { .take(take($0)) }
            + UsageAgentDelivery.allCases.map { .agentDelivery(take: UUID(), $0) }
            + UsageCommandResult.allCases.map { .commandResult(take: UUID(), $0) }
    }

    static func textOutsideConfigRefs(_ value: Any, path: String = "event") -> [String] {
        if value is ConfigRef { return [] }
        if value is String || value is Substring || value is Character { return [path] }
        return Mirror(reflecting: value).children.enumerated().flatMap { index, child in
            textOutsideConfigRefs(child.value, path: "\(path).\(child.label ?? String(index))")
        }
    }

    @Test func anEventHoldsNoTextOutsideAConfigReference() {
        for event in Self.everyEvent {
            #expect(Self.textOutsideConfigRefs(event).isEmpty, "\(event)")
        }
        #expect(Self.textOutsideConfigRefs(["plain words"]) == ["event.0"])
    }

    @Test func aTakeNamesItsModeEngineAndConnectionByReference() {
        let take = Self.take()
        #expect(take.mode?.id == "email")
        #expect(take.output == .agent)
        #expect(take.engine.id == "parakeet")
        #expect(take.rewrite?.connection.id == "fast")
        #expect(take.rewrite?.model.id == "flash")
        #expect(take.rewrite?.provider == .gemini)
    }

    @Test func aCommandResultReadsOnlyACommandOutcome() {
        #expect(UsageCommandResult(.commandStarted) == .started)
        #expect(UsageCommandResult(.commandNeedsChoice) == .needsChoice)
        #expect(UsageCommandResult(.command) == .done)
        #expect(UsageCommandResult(.inserted) == nil)
        #expect(UsageCommandResult(.cancelled) == nil)
    }

    @Test func theSinkGetsEveryEventInTheOrderSent() async {
        let sink = Collected()
        let channel = UsageChannel(sink: sink)
        let sent = Self.everyEvent
        for event in sent { channel.send(event) }
        await waitUntil { sink.events.withLock { $0.count } == sent.count }
        #expect(sink.events.withLock { $0 } == sent)
    }

    @Test func aStalledSinkNeverHoldsUpTheSenderAndGetsTheNewestEvents() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let sink = Collected(gate: gate)
        let channel = UsageChannel(sink: sink, bufferLimit: 3)
        let ids = (0..<50).map { _ in UUID() }
        channel.send(.commandResult(take: ids[0], .done))
        await waitUntil { sink.events.withLock { $0.count } == 1 }
        for id in ids.dropFirst() { channel.send(.commandResult(take: id, .done)) }
        open.finish()
        await waitUntil { sink.events.withLock { $0.count } == 4 }
        #expect(sink.events.withLock { $0 } == ([ids[0]] + ids.suffix(3)).map { .commandResult(take: $0, .done) })
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
