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
    private let released = Mutex(0)
    private let gates: Bool

    init(gate: AsyncStream<Void>? = nil, gates: Bool = false) {
        self.gate = gate
        self.gates = gates
    }

    func release(through count: Int) { released.withLock { $0 = count } }

    func record(_ event: UsageEvent) async {
        let count = events.withLock { $0.append(event); return $0.count }
        if let gate { for await _ in gate { break } }
        guard gates else { return }
        let deadline = ContinuousClock.now + .seconds(60)
        while released.withLock({ $0 }) < count, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    }
}

struct UsageTests {
    static let connection = Connection(id: "fast", name: "Fast", provider: .openaiCompatible, model: "flash", keyRef: "keyscribe.llm.fast")

    static let email = ModeStore.starterModes().first { $0.id == "email" }!

    static func take(_ outcome: UsageTake.Outcome = .inserted) -> UsageTake {
        UsageTake(
            id: UUID(), mode: email, engine: NamedEngine(id: "parakeet"), outcome: outcome, audioSeconds: 2.5,
            stageMillis: [.transcribe: 120, .rewrite: 800],
            rewrite: .init(connection, result: .fellBack, redaction: true, issuedTokens: 2),
            insertion: .init(method: .paste, decision: .clipboardFallback(reason: .focusChanged)),
            agentDelivery: .queued, agent: ConfigRef(AgentKind(id: "claude", displayName: "Claude", connectorName: "")),
            command: .started, stoppedAtLimit: true,
            trigger: .init(pressStyle: .holdOrTap, key: try! KeyDescriptor(parsing: "right_option")),
            modeChoice: .triggerKey, inputTransport: .bluetooth)
    }

    static var everyEvent: [UsageEvent] {
        let outcomes: [UsageTake.Outcome] = [.inserted, .copied, .localFallback, .noSpeech, .command, .answered, .cancelled(afterRelease: true)]
            + UsageFailure.allCases.map { .failed($0) }
        return outcomes.map { .take(take($0)) }
            + UsageAgentDelivery.allCases.map { .agentDelivery(take: UUID(), $0) }
            + UsageCommandResult.allCases.map { .commandResult(take: UUID(), $0) }
            + [.dropped(3)]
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

    @Test func aTakeNamesItsModeEngineConnectionAndAgentByReference() {
        let take = Self.take()
        #expect(take.mode == .builtIn("email"))
        #expect(take.output == .cursor)
        #expect(take.engine == .builtIn("parakeet"))
        #expect(take.rewrite?.connection == .custom)
        #expect(take.rewrite?.model == .custom)
        #expect(take.rewrite?.provider == .openaiCompatible)
        #expect(take.agent == .builtIn("claude"))
        #expect(take.trigger == .init(pressStyle: .holdOrTap, key: .modifier))
        #expect(take.modeChoice == .triggerKey)
        #expect(take.inputTransport == .bluetooth)
    }

    static func mode(_ id: String, seed: String?) -> Mode {
        var mode = Mode(id: id, name: id)
        mode.seedId = seed
        return mode
    }

    static let modeOrigins: [(Mode, ConfigRef)] = [
        (email, .builtIn("email")),
        (mode("email", seed: "email"), .builtIn("email")),
        (mode("email", seed: nil), .custom),
        (mode("email-2", seed: nil), .custom),
        (mode("email-2", seed: "email"), .custom),
        (mode("notes", seed: "email"), .custom),
        (mode("my-notes", seed: "my-notes"), .custom),
        (Mode.direct, .builtIn(Mode.directId)),
        (Mode.agentMode, .builtIn(Mode.agentModeId)),
        (Mode.voiceCommands, .builtIn(Mode.voiceCommandsId)),
        (ModeTemplateInstantiation.materialize(template: email, existing: [email], connections: []).mode, .custom),
        (ModeTemplateInstantiation.materialize(template: email, existing: [], connections: []).mode, .builtIn("email")),
    ]

    @Test(arguments: modeOrigins)
    func aModeIsBuiltInOnlyAtItsCatalogIdWithItsOwnSeed(mode: Mode, expected: ConfigRef) {
        #expect(ConfigRef(mode) == expected, "\(mode.id) seed \(mode.seedId ?? "nil")")
    }

    static func connection(_ provider: Connection.Provider, model: String = "m", baseUrl: String? = nil, auth: Connection.AuthMethod? = nil) -> Connection {
        Connection(id: "my-own-name", name: "My Own Name", provider: provider, model: model, keyRef: "k", baseUrl: baseUrl, authMethod: auth)
    }

    static let firstParty = [Connection.Provider.openai, .anthropic, .gemini].map {
        ConnectionPreset(id: "first-\($0.rawValue)", name: $0.rawValue, provider: $0, defaultModel: "default")
    }
    static let hosted = ConnectionPreset(
        id: "hosted", name: "Hosted", provider: .openaiCompatible, baseURL: "https://api.hosted.example/v1", defaultModel: "small")
    static let customEntry = ConnectionPreset(
        id: "custom", name: "Custom AI", provider: .openaiCompatible, baseURL: nil, defaultModel: "",
        allowedAuthMethods: [.none, .apiKey, .tokenCommand])
    static let openLineup = firstParty + [hosted, customEntry]
    static let proxy = ConnectionPreset(
        id: "proxy", name: "Proxy", provider: .openaiCompatible, baseURL: "https://proxy.example.com/v1", defaultModel: "standard",
        allowedAuthMethods: [.tokenCommand], defaultAuthMethod: .tokenCommand)
    static let openProxy = ConnectionPreset(
        id: "proxy-open", name: "Proxy (No Auth)", provider: .openaiCompatible, baseURL: "https://proxy.example.com/v1",
        defaultModel: "standard", allowedAuthMethods: [.none], defaultAuthMethod: .none)
    static let swappedLineup = [proxy, openProxy]

    static let connectionOrigins: [(Connection, [ConnectionPreset], ConfigRef, ConfigRef)] = [
        (connection(.gemini, model: "flash"), openLineup, .builtIn("first-gemini"), .builtIn("flash")),
        (connection(.anthropic), openLineup, .builtIn("first-anthropic"), .builtIn("m")),
        (connection(.openai, baseUrl: "  "), openLineup, .builtIn("first-openai"), .builtIn("m")),
        (connection(.openai, baseUrl: "http://127.0.0.1:11234/v1"), openLineup, .custom, .custom),
        (connection(.openaiCompatible, baseUrl: "HTTPS://api.hosted.example/v1/"), openLineup, .builtIn("hosted"), .builtIn("m")),
        (connection(.openaiCompatible, model: "my-finetune", baseUrl: "http://127.0.0.1:11234/v1"), openLineup, .custom, .custom),
        (connection(.openaiCompatible, baseUrl: nil, auth: Connection.AuthMethod.none), openLineup, .custom, .custom),
        (connection(.gemini, model: "flash"), swappedLineup, .custom, .custom),
        (connection(.openaiCompatible, baseUrl: "https://api.hosted.example/v1"), swappedLineup, .custom, .custom),
        (connection(.openaiCompatible, baseUrl: "https://proxy.example.com/v1", auth: .tokenCommand), swappedLineup,
         .builtIn("proxy"), .builtIn("m")),
        (connection(.openaiCompatible, baseUrl: "https://proxy.example.com/v1", auth: Connection.AuthMethod.none), swappedLineup,
         .builtIn("proxy-open"), .builtIn("m")),
        (connection(.openaiCompatible, baseUrl: nil, auth: .tokenCommand), swappedLineup, .custom, .custom),
    ]

    @Test(arguments: connectionOrigins)
    func aConnectionIsTheServiceItMatchesInTheLineupTheBuildShipsAndItsModelIsReportedOnlyThere(
        connection: Connection, lineup: [ConnectionPreset], service: ConfigRef, model: ConfigRef
    ) {
        #expect(ConfigRef(connection, lineup: lineup) == service)
        #expect(ConfigRef(model: connection, lineup: lineup) == model)
    }

    @Test func everyServiceTheCompiledLineupShipsIsReportedAsItselfAndAnyOtherEndpointAsCustom() {
        for preset in AIServiceCatalog.all where !preset.isCustom {
            let made = Connection(
                id: "mine", name: "Mine", provider: preset.provider, model: preset.defaultModel, keyRef: "k",
                baseUrl: preset.baseURL, authMethod: preset.defaultAuthMethod)
            let reported = ConfigRef(made)
            let sameEndpoint = AIServiceCatalog.all.filter {
                $0.provider == preset.provider && ConnectionPreset.normalize($0.baseURL) == ConnectionPreset.normalize(preset.baseURL)
            }
            #expect(sameEndpoint.contains { reported == .builtIn($0.id) }, "\(preset.id) reported \(reported)")
            #expect(ConfigRef(model: made) == .builtIn(preset.defaultModel))
        }
        let elsewhere = Connection(
            id: "mine", name: "Mine", provider: .openaiCompatible, model: "m", keyRef: "k", baseUrl: "http://127.0.0.1:1/v1")
        #expect(ConfigRef(elsewhere) == .custom)
        #expect(ConfigRef(model: elsewhere) == .custom)
    }

    @Test(arguments: [("right_option", UsageTake.KeyKind.modifier), ("fn", .modifier), ("cmd+shift+d", .chord), ("f13", .chord), ("mouse4", .mouseButton)])
    func aTriggerNamesTheKindOfKeyNotTheKey(key: String, kind: UsageTake.KeyKind) throws {
        let trigger = UsageTake.Trigger(pressStyle: .doubleTap, key: try KeyDescriptor(parsing: key))
        #expect(trigger.key == kind)
        #expect(trigger.pressStyle == .doubleTap)
    }

    static let shapes: [Int: UInt64] = [2: 8_473_493_065_947_820_548]

    static var shapeSample: [UsageEvent] {
        let take = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))
        let outcomes: [UsageTake.Outcome] = [.inserted, .copied, .localFallback, .noSpeech, .command, .answered, .cancelled(afterRelease: true)]
            + UsageFailure.allCases.map { .failed($0) }
        let full = { (outcome: UsageTake.Outcome) in
            UsageEvent.take(UsageTake(
                id: take, mode: email, engine: NamedEngine(id: "parakeet"), outcome: outcome, audioSeconds: 2.5,
                stageMillis: [.transcribe: 120], rewrite: .init(connection, result: .fellBack, redaction: true, issuedTokens: 2),
                insertion: .init(method: .paste, decision: .clipboardFallback(reason: .focusChanged)), agentDelivery: .queued,
                agent: ConfigRef(AgentKind(id: "claude", displayName: "Claude", connectorName: "")), command: .started,
                stoppedAtLimit: true, trigger: .init(pressStyle: .holdOrTap, key: .chord), modeChoice: .triggerKey,
                inputTransport: .bluetooth))
        }
        let bare = UsageEvent.take(UsageTake(
            id: take, mode: nil, engine: NamedEngine(id: "parakeet"), outcome: .noSpeech, audioSeconds: nil, stageMillis: [:],
            rewrite: nil, insertion: nil, agentDelivery: nil, agent: nil, command: nil, stoppedAtLimit: false, trigger: nil,
            modeChoice: nil, inputTransport: nil))
        return outcomes.map(full) + [bare]
            + UsageAgentDelivery.allCases.map { .agentDelivery(take: take, $0) }
            + UsageCommandResult.allCases.map { .commandResult(take: take, $0) }
            + UsageTake.Rewrite.Result.allCases.map { .take(UsageTake(
                id: take, mode: nil, engine: NamedEngine(id: "parakeet"), outcome: .inserted, audioSeconds: nil, stageMillis: [:],
                rewrite: .init(connection, result: $0, redaction: false, issuedTokens: 0), insertion: nil, agentDelivery: nil,
                agent: .custom, command: nil, stoppedAtLimit: false,
                trigger: .init(pressStyle: .holdOrTap, key: UsageTake.KeyKind.allCases[0]), modeChoice: nil,
                inputTransport: InputTransport.allCases.last)) }
            + UsageTake.KeyKind.allCases.map { key in .take(UsageTake(
                id: take, mode: nil, engine: NamedEngine(id: "parakeet"), outcome: .inserted, audioSeconds: nil, stageMillis: [:],
                rewrite: nil, insertion: nil, agentDelivery: nil, agent: nil, command: nil, stoppedAtLimit: false,
                trigger: .init(pressStyle: .tapToToggle, key: key), modeChoice: nil, inputTransport: nil)) }
            + InputTransport.allCases.map { transport in .take(UsageTake(
                id: take, mode: nil, engine: NamedEngine(id: "parakeet"), outcome: .inserted, audioSeconds: nil, stageMillis: [:],
                rewrite: nil, insertion: nil, agentDelivery: nil, agent: nil, command: nil, stoppedAtLimit: false, trigger: nil,
                modeChoice: nil, inputTransport: transport)) }
            + [.dropped(7)]
    }

    static func fingerprint(_ events: [UsageEvent]) -> UInt64 {
        events.map { String(reflecting: $0) }.joined(separator: "\n").utf8.reduce(14_695_981_039_346_656_037 as UInt64) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
    }

    @Test func anEventShapeChangeBumpsTheSchemaVersion() {
        let shape = Self.fingerprint(Self.shapeSample)
        #expect(
            Self.shapes[UsageEvent.schemaVersion] == shape,
            "The usage event shape changed: bump UsageEvent.schemaVersion and pin \(shape) under the new version")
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
        await waitUntil { sink.events.withLock { $0.count } == 5 }
        #expect(sink.events.withLock { $0 } == [.commandResult(take: ids[0], .done), .dropped(46)] + ids.suffix(3).map { .commandResult(take: $0, .done) })
    }

    static let dropBursts: [([Int], [Int])] = [
        ([3], []),
        ([4], [1]),
        ([10, 0], [7, 0]),
        ([5, 2], [2, 0]),
        ([5, 5], [2, 2]),
        ([2, 9, 3], [0, 6, 0]),
    ]

    @Test(arguments: dropBursts)
    func eachBurstThatOverflowsIsReportedOnceAheadOfTheNextEventDelivered(bursts: [Int], dropped: [Int]) async {
        let sink = Collected(gates: true)
        let channel = UsageChannel(sink: sink, bufferLimit: 3)
        var expected: [UsageEvent] = []
        for (burst, lost) in zip(bursts, dropped) {
            let first = UsageEvent.commandResult(take: UUID(), .done)
            channel.send(first)
            await waitUntil { sink.events.withLock { $0.count } == expected.count + 1 }
            expected.append(first)
            let ids = (0..<burst).map { _ in UUID() }
            for id in ids { channel.send(.commandResult(take: id, .started)) }
            if lost > 0 { expected.append(.dropped(lost)) }
            expected += ids.suffix(min(burst, 3)).map { .commandResult(take: $0, .started) }
            sink.release(through: expected.count)
            await waitUntil { sink.events.withLock { $0.count } == expected.count }
        }
        #expect(sink.events.withLock { $0 } == expected)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
