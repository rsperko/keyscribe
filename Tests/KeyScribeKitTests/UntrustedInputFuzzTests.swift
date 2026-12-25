import Foundation
import Testing
@testable import KeyScribeKit

struct UntrustedInputFuzzTests {
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func mutations(of seed: Data, count: Int, using rng: inout Seeded) -> [Data] {
        (0..<count).map { _ in
            var bytes = [UInt8](seed)
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                guard !bytes.isEmpty else { break }
                let at = Int.random(in: 0..<bytes.count, using: &rng)
                switch Int.random(in: 0..<3, using: &rng) {
                case 0: bytes[at] = UInt8.random(in: 0...255, using: &rng)
                case 1: bytes.remove(at: at)
                default: bytes.insert(UInt8.random(in: 0...255, using: &rng), at: at)
                }
            }
            return Data(bytes)
        }
    }

    static func noise(count: Int, using rng: inout Seeded) -> [Data] {
        (0..<count).map { _ in Data((0..<Int.random(in: 0...512, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }) }
    }

    static func cuts(of whole: Data) -> [Data] {
        let shifted = (Data([0x7B]) + whole).dropFirst()
        return (0..<whole.count).flatMap { [whole.prefix($0), shifted.prefix($0)] }
    }

    static func request(_ head: String, body: String = "") -> Data {
        Data((head + "\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body).utf8)
    }

    static let bridgeRequests = [
        request("POST /event HTTP/1.1\r\nAuthorization: Bearer t0k", body: #"{"op":"hello","session":"s","pid":1}"#),
        request("POST /poll HTTP/1.1", body: "{}"),
        Data("GET /health HTTP/1.1\r\nHost: ks\r\n\r\n".utf8),
    ]

    static let lengthEdges = [
        "\(AgentBridgeCodec.maxFrameBytes)", "\(AgentBridgeCodec.maxFrameBytes + 1)", "-1", "99999999999999999999999", " 3", "3 ", "0x3", "",
    ].map { Data("POST /poll HTTP/1.1\r\nContent-Length: \($0)\r\n\r\nabc".utf8) }

    @Test func everyCutOfABridgeRequestWaitsForTheRestInsteadOfActing() {
        for whole in Self.bridgeRequests {
            guard case .request = AgentBridgeHTTP.parse(whole) else { Issue.record("seed does not parse"); continue }
            for cut in Self.cuts(of: whole) {
                #expect(AgentBridgeHTTP.parse(cut) == .incomplete, "cut at \(cut.count) of \(whole.count)")
            }
        }
    }

    @Test func mangledBridgeRequestsNeverCrashAndNeverYieldARequestShorterThanItDeclares() {
        var rng = Seeded(state: 0x5EED_B41D)
        let inputs = (Self.bridgeRequests + Self.lengthEdges).flatMap { [$0] + Self.mutations(of: $0, count: 1500, using: &rng) }
        var parsed = 0
        for input in inputs {
            guard case .request(let request) = AgentBridgeHTTP.parse(input) else { continue }
            parsed += 1
            let declared = request.headers["content-length"].flatMap(Int.init) ?? 0
            #expect(request.body.count == declared)
            #expect(declared <= AgentBridgeCodec.maxFrameBytes)
        }
        #expect(parsed > Self.bridgeRequests.count)
    }

    static let bridgeEvents = [
        #"{"op":"hello","protocol":3,"agent":"pi","agentVersion":"1","session":"s1","pid":42,"connectorPid":43,"instance":"i1","features":["submit","label"],"title":"Fix the build","prompts":2,"idle":true,"gap":true,"connection":"c1","installation":"in1","environment":{"TMUX":"/tmp/t,1,0"},"cwd":"/w","waiting":{"kind":"approval","title":"Run it?","tool":"bash","detail":"ls","said":"May I?"},"turn":"t0","label":"one"}"#,
        #"{"op":"fronted","request":"r1","session":"s2"}"#,
        #"{"op":"renamed","request":"r2"}"#,
        #"{"op":"checked","request":"r1","check":"k1","state":"seen","reason":"filled","turn":"t1","handedAt":1700000000000,"seenAt":1700000000100,"altered":false,"withDraft":true,"promptBox":"empty","miss":"none"}"#,
        #"{"op":"refused","request":"r1","reason":"filled","detail":"text in the box"}"#,
        #"{"op":"waiting","session":"s1","waiting":{"kind":"question","title":"Pick one","said":"Which?"}}"#,
        #"{"op":"turnStarted","session":"s1","turn":"t2","prompt":"go","opening":true}"#,
        #"{"op":"turnComplete","session":"s1","turn":"t2","reason":"done","answer":"All tests pass.","from":"agent","prompt":"go","accepted":[{"digest":"d1","at":1700000000000,"host":true},{"digest":"d2"}]}"#,
        #"{"op":"shown","session":"s1","on":false,"draft":true,"newConversation":true,"problem":"not focused","pageConversation":"p1","visible":["s1","s2"],"disconnected":"s3"}"#,
        #"{"op":"notify","session":"s1","turn":"t2","on":true}"#,
        #"{"op":"absorbed","session":"s1","turn":"t3","prompt":"more","request":"r2"}"#,
    ].map { Data($0.utf8) }

    static func bridgeCommands() throws -> [Data] {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let commands: [AgentCommand] = [
            .submit(id: "c1", expectedSession: "s1", text: "run the tests", expectedPrompts: 2, expiresAt: at, images: ["/i.png"], box: true, merge: true),
            .status(id: "c2", expectedSession: "s1", text: "“one”"),
            .focus(id: "c3", expectedSession: "s1", expiresAt: at, definition: "d"),
            .quiet(id: "c4", expectedSession: "s1"),
            .admit(id: "c5", expectedSession: "s1"),
            .check(id: "c6", expectedSession: "s1", request: "r1", expiresAt: at),
            .start(id: "c7", expectedSession: "s1", text: "new work", expiresAt: at),
            .front(id: "c8", expectedSession: "s1", expiresAt: at, show: true),
            .rename(id: "c9", expectedSession: "s1", text: "Next name", expiresAt: at),
        ]
        return try [AgentBridgeCodec.encode(commands)] + commands.map { try AgentBridgeCodec.encode([$0]) }
    }

    @Test func everyBridgeSeedDecodes() throws {
        for event in Self.bridgeEvents { #expect((try? AgentBridgeCodec.decodeFrame(event)) != nil, "\(String(decoding: event, as: UTF8.self))") }
        for commands in try Self.bridgeCommands() { #expect((try? AgentBridgeCodec.decodeCommands(commands))?.isEmpty == false) }
    }

    @Test func noCutOfABridgeEventOrCommandListDecodes() throws {
        for whole in Self.bridgeEvents {
            for cut in Self.cuts(of: whole) { #expect((try? AgentBridgeCodec.decodeFrame(cut)) == nil, "cut at \(cut.count)") }
        }
        for whole in try Self.bridgeCommands() {
            for cut in Self.cuts(of: whole) { #expect((try? AgentBridgeCodec.decodeCommands(cut)) == nil, "cut at \(cut.count)") }
        }
    }

    @Test func mangledBridgeEventsAndCommandListsNeverCrash() throws {
        var rng = Seeded(state: 0xB41D_E7E7)
        for input in Self.bridgeEvents.flatMap({ Self.mutations(of: $0, count: 1500, using: &rng) }) {
            _ = try? AgentBridgeCodec.decodeFrame(input)
        }
        for input in try Self.bridgeCommands().flatMap({ Self.mutations(of: $0, count: 1500, using: &rng) }) {
            _ = try? AgentBridgeCodec.decodeCommands(input)
        }
    }

    @Test func randomBytesAreNeitherARequestNorAnEventNorCommands() {
        var rng = Seeded(state: 0x0B5E_55ED)
        for input in Self.noise(count: 3000, using: &rng) {
            if case .request = AgentBridgeHTTP.parse(input) { Issue.record("random bytes parsed as a request") }
            #expect((try? AgentBridgeCodec.decodeFrame(input)) == nil)
            #expect((try? AgentBridgeCodec.decodeCommands(input)) == nil)
        }
    }

    static func configSeeds() throws -> [ConfigSeed] {
        let mode = try #require(ModeStore.starterModes().first)
        let connections = """
            schema_version = 1

            [[connection]]
            id = "local"
            name = "Local"
            provider = "openai_compatible"
            model = "m"
            key_ref = "k"
            base_url = "http://127.0.0.1:1/v1"
            """
        return [
            ("settings", try SettingsStore.encode(.defaults), { _ = try SettingsStore.decode(from: $0) }, { _ = SettingsStore.unknownKeys(in: $0) }),
            ("mode", try ModeStore.encode(mode), { _ = try ModeStore.decode(from: $0, id: mode.id) }, { _ = ModeStore.unknownKeys(in: $0) }),
            ("connections", connections, { _ = try ConnectionStore.decode(from: $0) }, { _ = ConnectionStore.unknownKeys(in: $0) }),
        ]
    }

    static let badTableHeaders = ["[é]\n", "[[é]]\n", "[=]\n", "[.a]\n", "[ é]\n", "[a]\n[é.b]\n", "[\n]\n"]

    typealias ConfigSeed = (name: String, text: String, decode: (String) throws -> Void, keys: (String) -> Void)

    static func decodesOrFailsAsAConfigError(_ seed: ConfigSeed, _ text: String) {
        seed.keys(text)
        do { try seed.decode(text) } catch is ConfigError {} catch {
            Issue.record("\(seed.name) threw \(type(of: error)), not a ConfigError, for \(text.debugDescription)")
        }
    }

    @Test func everyCutAndMangleOfAConfigFileFailsAsAConfigErrorOrDecodesWithoutCrashing() throws {
        var rng = Seeded(state: 0xC0F1_6000)
        for seed in try Self.configSeeds() {
            try seed.decode(seed.text)
            let whole = Data(seed.text.utf8)
            for input in (0..<whole.count).map({ whole.prefix($0) }) + Self.mutations(of: whole, count: 800, using: &rng) {
                Self.decodesOrFailsAsAConfigError(seed, String(decoding: input, as: UTF8.self))
            }
        }
    }

    @Test func aConfigFileWithABadTableHeaderFailsAsAConfigError() throws {
        for seed in try Self.configSeeds() {
            for header in Self.badTableHeaders {
                let text = seed.text + "\n" + header
                seed.keys(text)
                #expect(throws: ConfigError.self, "\(seed.name): \(text.debugDescription)") { try seed.decode(text) }
            }
        }
    }

    @Test func randomBytesAsAConfigFileFailAsAConfigErrorOrDecodeWithoutCrashing() throws {
        var rng = Seeded(state: 0xC0F1_6001)
        let seeds = try Self.configSeeds()
        for input in Self.noise(count: 1500, using: &rng) {
            for seed in seeds { Self.decodesOrFailsAsAConfigError(seed, String(decoding: input, as: UTF8.self)) }
        }
    }

    @Test func aCodexConfigWithABadTableHeaderIsUnreadableAndNothingIsAdded() {
        for header in Self.badTableHeaders {
            let text = "model = \"gpt-6\"\n" + header
            #expect(CodexTitleItem.inspect(text) == .unreadable, "\(text.debugDescription)")
            #expect(CodexTitleItem.adding(to: text) == nil, "\(text.debugDescription)")
        }
    }

    @Test func mangledCodexConfigsNeverCrash() {
        var rng = Seeded(state: 0xC0DE_C0F1)
        let seed = Data("# mine\nmodel = \"gpt-6\"\n\n[profiles.fast]\nmodel = \"x\"\n\n[tui]\nterminal_title = [\"spinner\", \"project\"]\n".utf8)
        for input in Self.cuts(of: seed) + Self.mutations(of: seed, count: 1500, using: &rng) + Self.noise(count: 500, using: &rng) {
            let text = String(decoding: input, as: UTF8.self)
            _ = CodexTitleItem.inspect(text)
            if let added = CodexTitleItem.adding(to: text) { _ = CodexTitleItem.removing(from: added.text, record: added.record) }
        }
    }
}
