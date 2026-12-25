import Foundation

public enum AgentCommand: Equatable, Sendable {
    case submit(id: String, expectedSession: String, text: String, expectedPrompts: Int? = nil, expiresAt: Date, images: [String] = [], box: Bool = false, merge: Bool = false)
    case status(id: String, expectedSession: String, text: String)
    case focus(id: String, expectedSession: String, expiresAt: Date, definition: String? = nil)
    case front(id: String, expectedSession: String, expiresAt: Date, show: Bool = false)
    case rename(id: String, expectedSession: String, text: String, expiresAt: Date)
    case quiet(id: String, expectedSession: String)
    case admit(id: String, expectedSession: String)
    case check(id: String, expectedSession: String, request: String, expiresAt: Date)
    case start(id: String, expectedSession: String, text: String, expiresAt: Date)

    public var id: String {
        switch self {
        case .submit(let id, _, _, _, _, _, _, _), .status(let id, _, _), .start(let id, _, _, _), .rename(let id, _, _, _): id
        case .focus(let id, _, _, _), .front(let id, _, _, _), .quiet(let id, _), .admit(let id, _), .check(let id, _, _, _): id
        }
    }

    public var expiresAt: Date? {
        switch self {
        case .focus(_, _, let expiresAt, _), .front(_, _, let expiresAt, _), .rename(_, _, _, let expiresAt),
             .submit(_, _, _, _, let expiresAt, _, _, _), .check(_, _, _, let expiresAt), .start(_, _, _, let expiresAt):
            expiresAt
        case .status, .quiet, .admit: nil
        }
    }

    public var isState: Bool {
        switch self {
        case .status, .quiet, .admit: true
        case .submit, .focus, .front, .rename, .check, .start: false
        }
    }
}

public struct AgentDeliveryReport: Equatable, Sendable {
    public enum State: String, Equatable, Sendable { case holding, handed, seen, refused, unknown }

    public var state: State
    public var reason: String?
    public var turn: String
    public var handedAt: Date?
    public var seenAt: Date?
    public var altered: Bool
    public var miss: String?
    public var promptBox: String?
    public var withDraft: Bool

    public init(
        state: State = .unknown, reason: String? = nil, turn: String = "", handedAt: Date? = nil, seenAt: Date? = nil,
        altered: Bool = false, miss: String? = nil, promptBox: String? = nil, withDraft: Bool = false
    ) {
        self.state = state
        self.reason = reason
        self.turn = turn
        self.handedAt = handedAt
        self.seenAt = seenAt
        self.altered = altered
        self.miss = miss
        self.promptBox = promptBox
        self.withDraft = withDraft
    }
}

public struct AgentPrompt: Equatable, Sendable, Codable {
    public var kind: String?
    public var title: String?
    public var tool: String?
    public var detail: String?
    public var said: String?
    public init(kind: String? = nil, title: String? = nil, tool: String? = nil, detail: String? = nil, said: String? = nil) {
        self.kind = kind
        self.title = title
        self.tool = tool
        self.detail = detail
        self.said = said
    }
}

public enum AgentBridgeFeature: String, Sendable {
    case accepted, box, check, checkOnReturn, fill, focus, focusDefinitions, images, label, merge, notify, promptDigest, readiness, start, steer
}

public enum AgentEvent: Equatable, Sendable {
    public struct Hello: Equatable, Sendable {
        public var protocolVersion: Int
        public var agent: String
        public var agentVersion: String
        public var instance: String
        public var session: String
        public var pid: Int
        public var connectorPid: Int?
        public var features: [String]
        public var title: String?
        public var prompts: Int?
        public var idle: Bool?
        public var gap: Bool?
        public var connection: String?
        public var installation: String?
        public var environment: [String: String]
        public var cwd: String?
        public var waiting: AgentPrompt?
        public var codeVersion: String?
        public var quiet: Bool
        public var turn: String?
        public var label: String?
        public init(
            protocolVersion: Int, agent: String, agentVersion: String, instance: String, session: String, pid: Int,
            connectorPid: Int? = nil, features: [String] = [], title: String? = nil, prompts: Int? = nil, idle: Bool? = nil, gap: Bool? = nil,
            connection: String? = nil, installation: String? = nil, environment: [String: String] = [:], cwd: String? = nil,
            waiting: AgentPrompt? = nil, codeVersion: String? = nil, quiet: Bool = false, turn: String? = nil, label: String? = nil
        ) {
            self.label = label
            self.turn = turn
            self.codeVersion = codeVersion
            self.quiet = quiet
            self.waiting = waiting
            self.cwd = cwd
            self.environment = environment
            self.connection = connection
            self.installation = installation
            self.prompts = prompts
            self.idle = idle
            self.gap = gap
            self.features = features
            self.title = title
            self.protocolVersion = protocolVersion
            self.agent = agent
            self.agentVersion = agentVersion
            self.instance = instance
            self.session = session
            self.pid = pid
            self.connectorPid = connectorPid
        }
    }

    case hello(Hello)
    case ack(request: String)
    case submitted(request: String, turn: String, report: AgentDeliveryReport = AgentDeliveryReport(state: .seen))
    case checked(request: String, check: String, report: AgentDeliveryReport)
    case refused(request: String, reason: String, detail: String? = nil)
    case typed(session: String, prompts: Int? = nil)
    case turnStarted(session: String, turn: String, prompt: String? = nil)
    case turnInput(session: String, turn: String, prompt: String)
    case absorbed(session: String, turn: String, prompt: String, request: String? = nil)
    case turnComplete(session: String, reason: String, answer: String, after: AgentTurnInput? = nil, turn: String? = nil)
    case undelivered(request: String, reason: String, handedOff: Bool, instance: String? = nil)
    case focused(request: String)
    case fronted(request: String, session: String? = nil)
    case renamed(request: String)
    case title(session: String, text: String)
    case waiting(session: String, prompt: AgentPrompt?)
    case notify(session: String, turn: String, on: Bool)
    case shown(
        session: String, on: Bool, draft: Bool = false, newConversation: Bool = false, problem: String? = nil, pageConversation: String? = nil,
        visible: [String]? = nil, disconnected: String? = nil, away: [AgentPageAway]? = nil, seq: Int? = nil, choices: [Int] = [])
}

public struct AgentPageAway: Codable, Equatable, Sendable {
    public var pageConversation: String?
    public var view: AgentPageView

    public init(pageConversation: String?, view: AgentPageView) {
        self.pageConversation = pageConversation
        self.view = view
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pageConversation: (try? values.decode(String.self, forKey: .pageConversation)).map { String($0.prefix(64)) },
            view: (try? values.decode(AgentPageView.Lenient.self, forKey: .view))?.value ?? .unknown)
    }

    struct List: Codable {
        var value: [AgentPageAway]?
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
        init(from decoder: Decoder) throws {
            guard var items = try? decoder.unkeyedContainer() else { return }
            var found: [AgentPageAway] = []
            while !items.isAtEnd, found.count < AgentBridgeCodec.visibleLimit {
                if let item = try? items.decode(AgentPageAway.self) { found.append(item) } else { _ = try? items.decode(Skipped.self) }
            }
            value = found
        }
        private struct Skipped: Decodable { init(from decoder: Decoder) {} }
    }
}

public struct AgentPageView: Codable, Equatable, Sendable {
    public static let unknown = AgentPageView(hasFocus: false, visibility: "")

    public struct Lenient: Codable, Sendable {
        public var value: AgentPageView?
        public init(from decoder: Decoder) throws { value = try? AgentPageView(from: decoder) }
        public func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }

    public var hasFocus: Bool
    public var visibility: String
    public var active: String?
    public var role: String?

    public init(hasFocus: Bool, visibility: String, active: String? = nil, role: String? = nil) {
        self.hasFocus = hasFocus
        self.visibility = Self.word(visibility) ?? "unknown"
        self.active = active.flatMap(Self.word)
        self.role = role.flatMap(Self.word)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            hasFocus: (try? values.decode(Bool.self, forKey: .hasFocus)) ?? false,
            visibility: (try? values.decode(String.self, forKey: .visibility)) ?? "",
            active: try? values.decode(String.self, forKey: .active),
            role: try? values.decode(String.self, forKey: .role))
    }

    public var described: String {
        let element = active.map { tag in role.map { "\(tag) (\($0))" } ?? tag } ?? "none"
        return "has focus: \(hasFocus ? "yes" : "no"), visibility: \(visibility), focused element: \(element)"
    }

    private static func word(_ text: String) -> String? {
        let kept = String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" }.prefix(32))
        return kept.isEmpty ? nil : kept
    }
}

extension AgentEvent {
    public var session: String? {
        switch self {
        case .hello(let hello): hello.session
        case .typed(let session, _), .turnStarted(let session, _, _), .turnInput(let session, _, _), .absorbed(let session, _, _, _), .turnComplete(let session, _, _, _, _),
             .title(let session, _), .waiting(let session, _), .notify(let session, _, _), .shown(let session, _, _, _, _, _, _, _, _, _, _): session
        case .ack, .submitted, .checked, .refused, .undelivered, .focused, .fronted, .renamed: nil
        }
    }

    public func renamingSession(_ rename: (String) -> String) -> AgentEvent {
        switch self {
        case .hello(var hello):
            hello.session = rename(hello.session)
            return .hello(hello)
        case .typed(let session, let prompts): return .typed(session: rename(session), prompts: prompts)
        case .turnStarted(let session, let turn, let prompt): return .turnStarted(session: rename(session), turn: turn, prompt: prompt)
        case .turnInput(let session, let turn, let prompt): return .turnInput(session: rename(session), turn: turn, prompt: prompt)
        case .absorbed(let session, let turn, let prompt, let request): return .absorbed(session: rename(session), turn: turn, prompt: prompt, request: request)
        case .turnComplete(let session, let reason, let answer, let after, let turn):
            return .turnComplete(session: rename(session), reason: reason, answer: answer, after: after, turn: turn)
        case .title(let session, let text): return .title(session: rename(session), text: text)
        case .waiting(let session, let prompt): return .waiting(session: rename(session), prompt: prompt)
        case .notify(let session, let turn, let on): return .notify(session: rename(session), turn: turn, on: on)
        case .shown(let session, let on, let draft, let newConversation, let problem, let pageConversation, let visible, let disconnected, let away,
                    let seq, let choices):
            return .shown(
                session: rename(session), on: on, draft: draft, newConversation: newConversation, problem: problem,
                pageConversation: pageConversation, visible: visible?.map(rename), disconnected: disconnected.map(rename), away: away,
                seq: seq, choices: choices)
        case .fronted(let request, let session): return .fronted(request: request, session: session.map(rename))
        case .ack, .submitted, .checked, .refused, .undelivered, .focused, .renamed: return self
        }
    }
}

extension AgentCommand {
    public func renamingSession(_ rename: (String) -> String) -> AgentCommand {
        switch self {
        case .submit(let id, let s, let text, let prompts, let expiresAt, let images, let box, let merge):
            .submit(id: id, expectedSession: rename(s), text: text, expectedPrompts: prompts, expiresAt: expiresAt, images: images, box: box, merge: merge)
        case .status(let id, let s, let text): .status(id: id, expectedSession: rename(s), text: text)
        case .focus(let id, let s, let expiresAt, let definition): .focus(id: id, expectedSession: rename(s), expiresAt: expiresAt, definition: definition)
        case .front(let id, let s, let expiresAt, let show): .front(id: id, expectedSession: rename(s), expiresAt: expiresAt, show: show)
        case .rename(let id, let s, let text, let expiresAt): .rename(id: id, expectedSession: rename(s), text: text, expiresAt: expiresAt)
        case .quiet(let id, let s): .quiet(id: id, expectedSession: rename(s))
        case .admit(let id, let s): .admit(id: id, expectedSession: rename(s))
        case .check(let id, let s, let request, let expiresAt): .check(id: id, expectedSession: rename(s), request: request, expiresAt: expiresAt)
        case .start(let id, let s, let text, let expiresAt): .start(id: id, expectedSession: rename(s), text: text, expiresAt: expiresAt)
        }
    }
}

extension AgentEvent.Hello {
    public var withoutContent: AgentEvent.Hello {
        var stripped = self
        stripped.title = nil
        stripped.prompts = nil
        stripped.waiting = nil
        stripped.environment = [:]
        stripped.turn = nil
        stripped.label = nil
        stripped.quiet = true
        return stripped
    }
}

extension AgentEvent.Hello {
    public var knownIdle: Bool { features.contains(AgentBridgeFeature.readiness.rawValue) && idle == true }
    public var reportsTurn: Bool { features.contains(AgentBridgeFeature.notify.rawValue) }
    public var resumesAfterGap: Bool { !features.contains(AgentBridgeFeature.readiness.rawValue) || gap != false }
}

public struct AgentAcceptedMessage: Equatable, Sendable {
    public var digest: String
    public var at: Date?
    public var fromHost: Bool

    public init(digest: String, at: Date?, fromHost: Bool = false) {
        self.digest = digest
        self.at = at
        self.fromHost = fromHost
    }
}

public struct AgentTurnInput: Equatable, Sendable {
    public enum Sender: String, CaseIterable, Sendable {
        case agent, task, schedule, other
    }

    public var from: Sender?
    public var prompt: String?
    public var accepted: [AgentAcceptedMessage]?

    public init(from: Sender?, prompt: String?, accepted: [AgentAcceptedMessage]? = nil) {
        self.from = from
        self.prompt = prompt
        self.accepted = accepted
    }
}

public enum AgentPromptDigest {
    public static func of(_ prompt: String) -> String {
        let plain = (prompt.hasPrefix("\u{200B}") ? String(prompt.dropFirst()) : prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in plain.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }
}

public enum AgentBridgeCodec {
    public static let protocolVersion = 3
    public static let maxFrameBytes = 256 * 1024
    public static let refusalDetailLimit = 300
    public static let acceptedLimit = 64
    public static let visibleLimit = 64

    public enum CodecError: Error, Equatable { case tooLarge, unknownOp(String), malformed }

    public struct Envelope: Equatable, Sendable {
        public var instance: String?
        public var connection: String?
        public init(instance: String?, connection: String?) {
            self.instance = instance
            self.connection = connection
        }
    }

    private struct AcceptedWire: Codable {
        var digest: String
        var at: Double?
        var host: Bool?
    }

    static let choicesLimit = 16

    private struct LenientInt: Codable {
        var value: Int?
        init(from decoder: Decoder) throws { value = try? Int(from: decoder) }
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }

    private struct LenientInts: Codable {
        var value: [Int] = []
        init(from decoder: Decoder) throws {
            guard var items = try? decoder.unkeyedContainer() else { return }
            while !items.isAtEnd, value.count < AgentBridgeCodec.choicesLimit {
                if let item = try? items.decode(Int.self) { value.append(item) } else if (try? items.decode(Skipped.self)) == nil { break }
            }
        }
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
        private struct Skipped: Decodable { init(from decoder: Decoder) {} }
    }

    private struct Wire: Codable {
        var op: String
        var id: String?
        var expectedSession: String?
        var text: String?
        var request: String?
        var turn: String?
        var reason: String?
        var detail: String?
        var session: String?
        var answer: String?
        var `protocol`: Int?
        var agent: String?
        var agentVersion: String?
        var instance: String?
        var pid: Int?
        var connectorPid: Int?
        var features: [String]?
        var expiresAt: Double?
        var title: String?
        var label: String?
        var prompts: Int?
        var opening: Bool?
        var expectedPrompts: Int?
        var gap: Bool?
        var idle: Bool?
        var connection: String?
        var installation: String?
        var environment: [String: String]?
        var cwd: String?
        var waiting: AgentPrompt?
        var codeVersion: String?
        var on: Bool?
        var images: [String]?
        var box: Bool?
        var merge: Bool?
        var promptBox: String?
        var withDraft: Bool?
        var draft: Bool?
        var newConversation: Bool?
        var problem: String?
        var pageConversation: String?
        var disconnected: String?
        var visible: [String]?
        var away: AgentPageAway.List?
        var seq: LenientInt?
        var choices: LenientInts?
        var state: String?
        var check: String?
        var handedAt: Double?
        var seenAt: Double?
        var altered: Bool?
        var miss: String?
        var definition: String?
        var show: Bool?
        var prompt: String?
        var from: String?
        var accepted: [AcceptedWire]?
    }

    public static let answerLimit = 448 * 1024

    public static func encodedSize(_ command: AgentCommand) -> Int {
        ((try? JSONEncoder().encode(wire(command)).count) ?? 0) + 1
    }

    public static func encode(_ commands: [AgentCommand]) throws -> Data {
        try JSONEncoder().encode(commands.map(wire))
    }

    public static func decodeCommands(_ data: Data) throws -> [AgentCommand] {
        try JSONDecoder().decode([Wire].self, from: data).map(command)
    }

    public static func decodeFrame(_ data: Data) throws -> (event: AgentEvent, envelope: Envelope) {
        guard data.count <= maxFrameBytes else { throw CodecError.tooLarge }
        let w = try JSONDecoder().decode(Wire.self, from: data)
        return (try event(w), Envelope(instance: w.instance, connection: w.connection))
    }

    public static func decodeEvent(_ data: Data) throws -> AgentEvent {
        try decodeFrame(data).event
    }

    private static func event(_ w: Wire) throws -> AgentEvent {
        switch w.op {
        case "hello":
            guard let p = w.protocol, let agent = w.agent, let instance = w.instance, let session = w.session, let pid = w.pid
            else { throw CodecError.malformed }
            return .hello(.init(
                protocolVersion: p, agent: agent, agentVersion: w.agentVersion ?? "", instance: instance, session: session, pid: pid,
                connectorPid: w.connectorPid, features: w.features ?? [], title: w.title, prompts: w.prompts, idle: w.idle, gap: w.gap, connection: w.connection,
                installation: w.installation, environment: w.environment ?? [:], cwd: w.cwd, waiting: w.waiting,
                codeVersion: w.codeVersion, turn: w.turn, label: w.label))
        case "ack":
            return .ack(request: try required(w.request))
        case "submitted":
            return .submitted(request: try required(w.request), turn: w.turn ?? "", report: report(w, state: .seen))
        case "checked":
            return .checked(
                request: try required(w.request), check: try required(w.check),
                report: report(w, state: w.state.flatMap(AgentDeliveryReport.State.init(rawValue:)) ?? .unknown))
        case "refused":
            let detail = w.detail.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(refusalDetailLimit)) }
            return .refused(request: try required(w.request), reason: w.reason ?? "", detail: detail?.isEmpty == false ? detail : nil)
        case "typed":
            return .typed(session: try required(w.session), prompts: w.prompts)
        case "absorbed":
            return .absorbed(session: try required(w.session), turn: try required(w.turn), prompt: try required(w.prompt), request: w.request)
        case "focused":
            return .focused(request: try required(w.request))
        case "fronted":
            return .fronted(request: try required(w.request), session: w.session)
        case "renamed":
            return .renamed(request: try required(w.request))
        case "title":
            return .title(session: try required(w.session), text: try required(w.text))
        case "turnStarted" where w.opening == true:
            return .turnInput(session: try required(w.session), turn: try required(w.turn), prompt: try required(w.prompt))
        case "turnStarted":
            return .turnStarted(session: try required(w.session), turn: try required(w.turn), prompt: w.prompt)
        case "waiting":
            return .waiting(session: try required(w.session), prompt: w.waiting)
        case "notify":
            guard let on = w.on else { throw CodecError.malformed }
            return .notify(session: try required(w.session), turn: w.turn ?? "", on: on)
        case "shown":
            guard let on = w.on else { throw CodecError.malformed }
            return .shown(session: try required(w.session), on: on, draft: w.draft ?? false, newConversation: w.newConversation ?? false,
                          problem: w.problem.map { String($0.prefix(300)) },
                          pageConversation: w.pageConversation.map { String($0.prefix(64)) },
                          visible: w.visible.map { $0.prefix(visibleLimit).map { String($0.prefix(512)) } },
                          disconnected: w.disconnected.map { String($0.prefix(512)) },
                          away: w.away?.value, seq: w.seq?.value, choices: Array((w.choices?.value ?? []).prefix(choicesLimit)))
        case "turnComplete":
            let from = w.from.flatMap(AgentTurnInput.Sender.init(rawValue:))
            let accepted = w.accepted.map {
                $0.suffix(acceptedLimit).map { AgentAcceptedMessage(digest: $0.digest, at: $0.at.map { Date(timeIntervalSince1970: $0 / 1000) }, fromHost: $0.host == true) }
            }
            let after = from == nil && w.prompt == nil && accepted == nil ? nil : AgentTurnInput(from: from, prompt: w.prompt, accepted: accepted)
            return .turnComplete(session: try required(w.session), reason: w.reason ?? "", answer: w.answer ?? "", after: after)
        default:
            throw CodecError.unknownOp(w.op)
        }
    }

    private static func report(_ w: Wire, state: AgentDeliveryReport.State) -> AgentDeliveryReport {
        AgentDeliveryReport(
            state: state, reason: w.reason, turn: w.turn ?? "",
            handedAt: w.handedAt.map { Date(timeIntervalSince1970: $0 / 1000) }, seenAt: w.seenAt.map { Date(timeIntervalSince1970: $0 / 1000) },
            altered: w.altered ?? false, miss: w.miss, promptBox: w.promptBox, withDraft: w.withDraft ?? false)
    }

    private static func required(_ value: String?) throws -> String {
        guard let value else { throw CodecError.malformed }
        return value
    }

    private static func wire(_ c: AgentCommand) -> Wire {
        switch c {
        case .submit(let id, let s, let t, let prompts, let expiresAt, let images, let box, let merge):
            Wire(op: "submit", id: id, expectedSession: s, text: t, expiresAt: milliseconds(expiresAt), expectedPrompts: prompts,
                 images: images.isEmpty ? nil : images, box: box ? true : nil, merge: merge ? true : nil)
        case .status(let id, let s, let t): Wire(op: "status", id: id, expectedSession: s, text: t)
        case .focus(let id, let s, let expiresAt, let definition):
            Wire(op: "focus", id: id, expectedSession: s, expiresAt: milliseconds(expiresAt), definition: definition)
        case .front(let id, let s, let expiresAt, let show):
            Wire(op: "front", id: id, expectedSession: s, expiresAt: milliseconds(expiresAt), show: show ? true : nil)
        case .rename(let id, let s, let text, let expiresAt):
            Wire(op: "rename", id: id, expectedSession: s, text: text, expiresAt: milliseconds(expiresAt))
        case .quiet(let id, let s): Wire(op: "quiet", id: id, expectedSession: s)
        case .admit(let id, let s): Wire(op: "admit", id: id, expectedSession: s)
        case .check(let id, let s, let request, let expiresAt):
            Wire(op: "check", id: id, expectedSession: s, request: request, expiresAt: milliseconds(expiresAt))
        case .start(let id, let s, let t, let expiresAt):
            Wire(op: "start", id: id, expectedSession: s, text: t, expiresAt: milliseconds(expiresAt))
        }
    }

    private static func milliseconds(_ date: Date) -> Double {
        (date.timeIntervalSince1970 * 1000).rounded()
    }

    private static func date(_ milliseconds: Double?) throws -> Date {
        guard let milliseconds else { throw CodecError.malformed }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    private static func command(_ w: Wire) throws -> AgentCommand {
        guard let id = w.id, let s = w.expectedSession else { throw CodecError.malformed }
        switch w.op {
        case "submit":
            return .submit(
                id: id, expectedSession: s, text: try required(w.text), expectedPrompts: w.expectedPrompts, expiresAt: try date(w.expiresAt),
                images: w.images ?? [], box: w.box ?? false, merge: w.merge ?? false)
        case "status": return .status(id: id, expectedSession: s, text: try required(w.text))
        case "focus": return .focus(id: id, expectedSession: s, expiresAt: try date(w.expiresAt), definition: w.definition)
        case "front":
            guard w.show != false else { throw CodecError.malformed }
            return .front(id: id, expectedSession: s, expiresAt: try date(w.expiresAt), show: w.show == true)
        case "rename": return .rename(id: id, expectedSession: s, text: try required(w.text), expiresAt: try date(w.expiresAt))
        case "quiet": return .quiet(id: id, expectedSession: s)
        case "admit": return .admit(id: id, expectedSession: s)
        case "check": return .check(id: id, expectedSession: s, request: try required(w.request), expiresAt: try date(w.expiresAt))
        case "start": return .start(id: id, expectedSession: s, text: try required(w.text), expiresAt: try date(w.expiresAt))
        default: throw CodecError.unknownOp(w.op)
        }
    }
}

public struct AgentCommandQueue: Sendable {
    public static let ackTimeout: TimeInterval = 5
    public static let activeWindow: TimeInterval = 5
    public static var ambiguityGrace: TimeInterval { activeWindow * 2 }

    public enum Undeliverable: String, Sendable { case instanceGone, ambiguous, connectionGap, retired, expired, cut }

    public struct Refusal: Equatable, Sendable {
        public var command: AgentCommand
        public var reason: Undeliverable
        public var handedOff: Bool
        public var instance: String? = nil
    }

    private struct Entry: Sendable {
        var command: AgentCommand
        var session: String
        var instance: String?
        var queuedAt: Date
        var handedOff = false
        var holder: String?
        var connection: String?
        var waitsForInstance = false
    }

    private struct InFlight: Sendable {
        var entry: Entry
        var deadline: Date?
    }

    private struct Registration: Sendable {
        var session: String
        var connection: String
        var since: Date
        var lastSeen: Date
    }

    private struct Registrations: Sendable {
        private var byInstance: [String: Registration] = [:]
        private var bySession: [String: Set<String>] = [:]

        subscript(instance: String) -> Registration? {
            get { byInstance[instance] }
            set {
                let old = byInstance[instance]
                byInstance[instance] = newValue
                guard old?.session != newValue?.session else { return }
                if let old {
                    bySession[old.session]?.remove(instance)
                    if bySession[old.session]?.isEmpty == true { bySession[old.session] = nil }
                }
                if let newValue { bySession[newValue.session, default: []].insert(instance) }
            }
        }

        func of(session: String) -> [(instance: String, registration: Registration)] {
            (bySession[session] ?? []).compactMap { instance in byInstance[instance].map { (instance, $0) } }
        }

        mutating func removeAll(where removing: (String, Registration) -> Bool) {
            for (instance, registration) in byInstance where removing(instance, registration) { self[instance] = nil }
        }
    }

    public struct Holder: Hashable, Sendable {
        public var instance: String
        public var connection: String
        public init(instance: String, connection: String) {
            self.instance = instance
            self.connection = connection
        }
    }

    private let window: TimeInterval
    private let ackWait: TimeInterval
    private var pending: [Entry] = []
    private var inFlight: [InFlight] = []
    private var registrations = Registrations()
    private var held: Set<Holder> = []

    public init(activeWindow: TimeInterval = Self.activeWindow, ackTimeout: TimeInterval = Self.ackTimeout) {
        window = activeWindow
        ackWait = ackTimeout
    }

    @discardableResult
    public mutating func hello(session: String, instance: String, connection: String, at now: Date) -> [Refusal] {
        registrations[instance] = Registration(session: session, connection: connection, since: now, lastSeen: now)
        let superseded: (Entry) -> Bool = { $0.holder == instance && ($0.session != session || $0.connection.map { $0 != connection } == true) }
        let issued = inFlight.map(\.entry).filter(superseded) + pending.filter(superseded)
        inFlight.removeAll { superseded($0.entry) }
        pending.removeAll(where: superseded)
        return issued.map { Refusal(command: $0.command, reason: .connectionGap, handedOff: true, instance: $0.holder) }
    }

    public mutating func retire() -> [Refusal] {
        let refusals = inFlight.map { Refusal(command: $0.entry.command, reason: .retired, handedOff: true) }
            + pending.map { Refusal(command: $0.command, reason: .retired, handedOff: $0.handedOff) }
        inFlight = []
        pending = []
        registrations = Registrations()
        return refusals
    }

    public mutating func retire(where retiring: (String) -> Bool) -> [Refusal] {
        let refusals = inFlight.filter { retiring($0.entry.session) }.map { Refusal(command: $0.entry.command, reason: .retired, handedOff: true) }
            + pending.filter { retiring($0.session) }.map { Refusal(command: $0.command, reason: .retired, handedOff: $0.handedOff) }
        inFlight.removeAll { retiring($0.entry.session) }
        pending.removeAll { retiring($0.session) }
        registrations.removeAll { retiring($1.session) }
        return refusals
    }

    public mutating func retire(instances: Set<String>) -> [Refusal] {
        let sessions = Set(instances.compactMap { registrations[$0]?.session })
        let refusals = retire(where: sessions.contains)
        for instance in instances { registrations[instance] = nil }
        return refusals
    }

    @discardableResult
    public mutating func forget(session: String) -> Bool {
        let forgotten = registrations.of(session: session)
        for (instance, _) in forgotten { registrations[instance] = nil }
        return !forgotten.isEmpty
    }

    public func isCurrent(instance: String, connection: String) -> Bool {
        registrations[instance]?.connection == connection
    }

    public mutating func connectionGap(session: String, instance: String) -> [Refusal] {
        let affected: (Entry) -> Bool = {
            $0.session == session && ($0.instance == nil || $0.instance == instance) && !($0.waitsForInstance && !$0.handedOff)
        }
        let issued = inFlight.map(\.entry).filter(affected).map { entry in
            var sent = entry
            sent.handedOff = true
            return sent
        }
        let waiting = pending.filter(affected)
        inFlight.removeAll { affected($0.entry) }
        pending.removeAll(where: affected)
        return (issued + waiting).map { Refusal(command: $0.command, reason: .connectionGap, handedOff: $0.handedOff, instance: $0.holder ?? $0.instance) }
    }

    public mutating func hold(_ holders: Set<Holder>, at now: Date, touchingReleased: Bool = true) {
        if touchingReleased {
            for released in held.subtracting(holders) { touch(instance: released.instance, connection: released.connection, at: now) }
        }
        held = holders
    }

    public mutating func touch(instance: String, connection: String, at now: Date) {
        guard isCurrent(instance: instance, connection: connection), let seen = registrations[instance]?.lastSeen else { return }
        registrations[instance]?.lastSeen = max(seen, now)
    }

    public mutating func enqueue(
        _ command: AgentCommand, for session: String, instance: String? = nil, waitsForInstance: Bool = false, at now: Date
    ) {
        let everyone = instance == nil && command.isState ? activeInstances(session: session, at: now) : []
        let reaching = instance.map { Set([$0]) } ?? (everyone.count > 1 ? Set(everyone) : nil)
        let stale: (Entry) -> Bool = { entry in
            !entry.handedOff && entry.session == session && Self.replaces(command, entry.command)
                && (reaching == nil || entry.instance.map { reaching?.contains($0) == true } ?? true)
        }
        pending.removeAll(where: stale)
        inFlight.removeAll { stale($0.entry) }
        guard everyone.count > 1 else {
            pending.append(Entry(command: command, session: session, instance: instance, queuedAt: now, waitsForInstance: waitsForInstance && instance != nil))
            return
        }
        pending += everyone.map { Entry(command: command, session: session, instance: $0, queuedAt: now) }
    }

    public mutating func enqueue(_ command: AgentCommand, for session: String, on holder: Holder, at now: Date) -> Bool {
        guard registrations[holder.instance]?.session == session, isCurrent(instance: holder.instance, connection: holder.connection),
              isLive(instance: holder.instance, at: now) else { return false }
        pending.append(Entry(command: command, session: session, instance: holder.instance, queuedAt: now,
                             holder: holder.instance, connection: holder.connection))
        return true
    }

    private static func replaces(_ later: AgentCommand, _ earlier: AgentCommand) -> Bool {
        switch (later, earlier) {
        case (.status, .status), (.quiet, .quiet), (.quiet, .admit), (.admit, .quiet), (.admit, .admit): true
        default: false
        }
    }

    public mutating func poll(session: String, instance: String, connection: String, at now: Date) -> [AgentCommand]? {
        poll([(session, instance)], connection: connection, at: now)[0]
    }

    public mutating func poll(_ members: [(session: String, instance: String)], connection: String, at now: Date) -> [[AgentCommand]?] {
        var waiting: [String: [Int]] = [:]
        for (index, entry) in pending.enumerated() { waiting[entry.session, default: []].append(index) }
        var taken: Set<Int> = []
        let budget = AgentBridgeCodec.answerLimit - 1
        var room = budget
        var full = false
        let found = members.map { session, instance -> [AgentCommand]? in
            guard registrations[instance]?.session == session, isCurrent(instance: instance, connection: connection) else { return nil }
            touch(instance: instance, connection: connection, at: now)
            guard let candidates = waiting[session] else { return [] }
            let sole = activeInstances(session: session, at: now) == [instance]
            let ready = candidates.filter { index in
                let entry = pending[index]
                guard !full, !taken.contains(index), !Self.expired(entry, at: now) else { return false }
                if let pinned = entry.connection { guard entry.holder == instance && pinned == connection else { return false } }
                else { guard entry.instance == instance || (entry.instance == nil && sole) else { return false } }
                let size = AgentBridgeCodec.encodedSize(entry.command)
                guard size <= room || room == budget else {
                    full = true
                    return false
                }
                room -= size
                return true
            }
            taken.formUnion(ready)
            inFlight += ready.map { index in
                var delivered = pending[index]
                delivered.holder = instance
                delivered.connection = connection
                return InFlight(entry: delivered, deadline: nil)
            }
            return ready.map { pending[$0].command }
        }
        if !taken.isEmpty { pending = pending.indices.filter { !taken.contains($0) }.map { pending[$0] } }
        return found
    }

    public mutating func written(_ sent: [Holder: Set<String>], at now: Date) {
        for index in inFlight.indices where Self.isWriting(inFlight[index], in: sent) {
            inFlight[index].entry.handedOff = true
            inFlight[index].deadline = now.addingTimeInterval(ackWait)
        }
    }

    public mutating func cut(_ sent: [Holder: Set<String>], at now: Date) -> [Refusal] {
        let isCut: (InFlight) -> Bool = { Self.isWriting($0, in: sent) }
        for index in inFlight.indices where isCut(inFlight[index]) && inFlight[index].entry.command.isState {
            inFlight[index].deadline = now.addingTimeInterval(ackWait)
        }
        let cut = inFlight.filter(isCut)
        inFlight.removeAll(where: isCut)
        return cut.filter { !$0.entry.command.isState }.map {
            Refusal(command: $0.entry.command, reason: .cut, handedOff: $0.entry.handedOff, instance: $0.entry.holder)
        }
    }



    private static func isWriting(_ sent: InFlight, in batch: [Holder: Set<String>]) -> Bool {
        guard sent.deadline == nil, let holder = sent.entry.holder, let connection = sent.entry.connection else { return false }
        return batch[Holder(instance: holder, connection: connection)]?.contains(sent.entry.command.id) == true
    }

    public mutating func accept(_ event: AgentEvent, from holder: Holder, at now: Date) -> Bool {
        guard let index = inFlight.firstIndex(where: { sent in
            let entry = sent.entry
            guard entry.holder == holder.instance, entry.connection == holder.connection, !Self.expired(entry, at: now) else { return false }
            switch (event, entry.command) {
            case (.fronted(let request, _), .front(let id, _, _, _)), (.renamed(let request), .rename(let id, _, _, _)):
                return request == id
            default: return false
            }
        }) else { return false }
        inFlight.remove(at: index)
        return true
    }

    public mutating func ack(_ id: String, instance: String, connection: String) {
        ack([Holder(instance: instance, connection: connection): [id]])
    }

    public mutating func ack(_ acks: [Holder: Set<String>]) {
        guard !acks.isEmpty else { return }
        inFlight.removeAll { sent in
            guard let holder = sent.entry.holder, let connection = sent.entry.connection else { return false }
            return acks[Holder(instance: holder, connection: connection)]?.contains(sent.entry.command.id) == true
        }
    }

    public mutating func tick(at now: Date) {
        requeue { $0.deadline.map { $0 <= now } == true }
    }

    public mutating func undeliverable(at now: Date) -> [Refusal] {
        let found = pending.enumerated().compactMap { index, entry in
            refusalReason(for: entry, at: now).map { (index, Refusal(command: entry.command, reason: $0, handedOff: entry.handedOff, instance: entry.holder ?? entry.instance)) }
        }
        for (index, _) in found.reversed() { pending.remove(at: index) }
        return found.map(\.1)
    }

    private static func expired(_ entry: Entry, at now: Date) -> Bool {
        entry.command.expiresAt.map { $0 <= now } == true
    }

    private func refusalReason(for entry: Entry, at now: Date) -> Undeliverable? {
        assess(entry, at: now).refusal
    }

    private struct Assessment {
        var refusal: Undeliverable?
        var changesAt: Date? = nil
    }

    private func assess(_ entry: Entry, at now: Date) -> Assessment {
        if Self.expired(entry, at: now) { return Assessment(refusal: .expired) }
        let active = activeInstances(session: entry.session, at: now)
        func waiting(_ times: Date?...) -> Assessment {
            Assessment(refusal: nil, changesAt: ([entry.command.expiresAt] + times).compactMap { $0 }.min())
        }
        if let holder = entry.holder, let pinned = entry.connection {
            guard isCurrent(instance: holder, connection: pinned) else { return Assessment(refusal: .connectionGap) }
            return active.contains(holder) ? waiting(goesQuiet(holder)) : Assessment(refusal: .instanceGone)
        }
        if let target = entry.instance {
            if entry.waitsForInstance { return waiting() }
            return active.contains(target) ? waiting(goesQuiet(target)) : Assessment(refusal: .instanceGone)
        }
        guard active.count > 1 else { return waiting() }
        let ambiguousAt = entry.queuedAt.addingTimeInterval(window * 2)
        guard now <= ambiguousAt else { return Assessment(refusal: .ambiguous) }
        return waiting(ambiguousAt.addingTimeInterval(Self.pastTheEdge), active.compactMap(goesQuiet).min())
    }

    public mutating func withdraw(_ id: String) -> Bool {
        guard let index = pending.firstIndex(where: { $0.command.id == id && !$0.handedOff }) else { return false }
        pending.remove(at: index)
        return true
    }

    public func activeInstances(session: String, at now: Date) -> [String] {
        registrations.of(session: session)
            .filter { live($0.instance, $0.registration, at: now) }
            .sorted { $0.registration.since > $1.registration.since }
            .map(\.instance)
    }

    public var isSettled: Bool { pending.isEmpty && inFlight.isEmpty }

    public func nextDue(at now: Date) -> Date? {
        (inFlight.compactMap(\.deadline) + pending.compactMap { due($0, at: now) }).min().map { max($0, now) }
    }

    public func nextDue(of id: String, at now: Date) -> Date? {
        pending.filter { $0.command.id == id }.compactMap { due($0, at: now) }.min().map { max($0, now) }
    }

    private func due(_ entry: Entry, at now: Date) -> Date? {
        let assessed = assess(entry, at: now)
        return assessed.refusal == nil ? assessed.changesAt : now
    }

    private static let pastTheEdge: TimeInterval = 0.001

    private func goesQuiet(_ instance: String) -> Date? {
        guard let registration = registrations[instance] else { return nil }
        guard !held.contains(Holder(instance: instance, connection: registration.connection)) else { return nil }
        return registration.lastSeen.addingTimeInterval(window + Self.pastTheEdge)
    }

    public var waitingSessions: Set<String> { Set(pending.map(\.session)) }

    public func isLive(session: String, at now: Date) -> Bool {
        registrations.of(session: session).contains { live($0.instance, $0.registration, at: now) }
    }

    public func isLive(instance: String, at now: Date) -> Bool {
        registrations[instance].map { live(instance, $0, at: now) } ?? false
    }

    private func live(_ instance: String, _ registration: Registration, at now: Date) -> Bool {
        held.contains(Holder(instance: instance, connection: registration.connection)) || now.timeIntervalSince(registration.lastSeen) <= window
    }

    private mutating func requeue(where shouldRequeue: (InFlight) -> Bool) {
        let expired = inFlight.filter(shouldRequeue)
        inFlight.removeAll(where: shouldRequeue)
        pending.insert(contentsOf: expired.map(\.entry), at: 0)
    }
}
