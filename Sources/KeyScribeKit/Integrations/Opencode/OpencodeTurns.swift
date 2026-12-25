import Foundation

public enum OpencodeChange: Equatable, Sendable {
    case event(AgentEvent)
    case listing
    case delivered(session: String, message: String, turn: String)
}

public struct OpencodeEvent: Sendable {
    enum Kind: String, Decodable, Sendable {
        case renamed = "session.renamed"
        case created = "session.created"
        case deleted = "session.deleted"
        case archived = "session.archived"
        case moved = "session.moved"
        case permissionAsked = "permission.asked"
        case formCreated = "form.created"
        case permissionReplied = "permission.replied"
        case formReplied = "form.replied"
        case formCancelled = "form.cancelled"
        case executionStarted = "session.execution.started"
        case textEnded = "session.text.ended"
        case executionSucceeded = "session.execution.succeeded"
        case executionInterrupted = "session.execution.interrupted"
        case executionFailed = "session.execution.failed"
        case inboxEnqueued = "session.inbox.enqueued"
        case inboxDelivered = "session.inbox.delivered"
    }

    let kind: Kind
    let data: Data

    public init?(_ data: Data) {
        struct Header: Decodable { var type: Kind }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return nil }
        kind = header.type
        self.data = data
    }
}

public struct OpencodeTurns: Sendable {
    public static let answerLimit = 8192
    public static let detailLimit = 1000
    public static let titleLimit = 300
    public static let pendingLimit = 32

    private struct Request: Sendable {
        var id: String
        var prompt: AgentPrompt
    }

    public struct Turn: Sendable {
        public let id: String
        public let created: Int?
    }

    public private(set) var running: [String: Turn] = [:]
    private var parents: [String: String] = [:]
    private var answer: [String: String] = [:]
    private var open: [String: [Request]] = [:]
    private var pending: [(session: String, inbox: String, digest: String)] = []
    private var userTitled: Set<String> = []

    public init() {}

    public static func isOurs(_ message: String) -> Bool { message.hasPrefix(OpencodeMessages.messagePrefix) }

    public func titledByUser(_ session: String) -> Bool { userTitled.contains(session) }

    public func asking(_ session: String, includingChildren: Bool = true) -> AgentPrompt? {
        open[session]?.last?.prompt ?? (includingChildren
            ? open.keys.sorted().lazy.filter { parents[$0] == session }.compactMap { open[$0]?.last?.prompt }.first : nil)
    }

    public mutating func seedPrompts(
        parents: [String: String], reads: [(permissions: Data?, forms: Data?)], key: (String) -> String
    ) -> [OpencodeChange] {
        let previouslyOpen = Set(open.keys.map { self.parents[$0] ?? $0 })
        let lineage = self.parents.merging(parents) { _, read in read }
        self.parents = lineage.compactMapValues { Self.root($0, parents: lineage) }
        open = [:]
        answer = [:]
        for (permissions, forms) in reads {
            for entry in permissions.flatMap(Self.listed) ?? [] {
                if let (session, request) = Self.permission(entry) { open[session, default: []].append(request) }
            }
            for entry in forms.flatMap(Self.listed) ?? [] {
                let state = (entry["state"] as? [String: Any])?["status"] as? String
                if state == nil || state == "pending", let (session, request) = Self.form(entry) { open[session, default: []].append(request) }
            }
        }
        return previouslyOpen.union(open.keys.map { self.parents[$0] ?? $0 }).map { waiting($0, key: key) }
    }

    private static func root(_ session: String, parents: [String: String]) -> String? {
        var seen: Set<String> = []
        var root = session
        while let parent = parents[root] {
            guard seen.insert(root).inserted else { return nil }
            root = parent
        }
        return root
    }

    public mutating func apply(_ data: Data, key: (String) -> String) -> [OpencodeChange] {
        guard let event = OpencodeEvent(data) else { return [] }
        return apply(event, key: key)
    }

    public mutating func apply(_ accepted: OpencodeEvent, key: (String) -> String) -> [OpencodeChange] {
        guard let event = OpencodeJSON.object(accepted.data), let body = event["data"] as? [String: Any] else { return [] }
        let session = OpencodeJSON.text(body["sessionID"])
        let child = session.flatMap { parents[$0] } != nil
        let created = OpencodeJSON.int(event["created"])
        switch accepted.kind {
        case .renamed:
            if let session {
                if event["location"] == nil { userTitled.insert(session) } else { userTitled.remove(session) }
            }
            return [.listing]
        case .created:
            if let id = session ?? OpencodeJSON.text(body["id"]), let parent = OpencodeJSON.text(body["parentID"]), id != parent, parents[id] == nil {
                parents[id] = parents[parent] ?? parent
            }
            return [.listing]
        case .deleted:
            guard let id = session ?? OpencodeJSON.text(body["id"]), parents[id] != nil else { return [.listing] }
            let changes = finish(id, reason: "disconnected", key: key)
            parents[id] = nil
            return changes + [.listing]
        case .archived, .moved:
            return [.listing]
        case .permissionAsked:
            guard let (session, request) = Self.permission(body) else { return [] }
            return ask(session, request, key: key)
        case .formCreated:
            guard let form = body["form"] as? [String: Any], let (session, request) = Self.form(form) else { return [] }
            return ask(session, request, key: key)
        case .permissionReplied:
            return settle(body["sessionID"], request: body["requestID"], key: key)
        case .formReplied, .formCancelled:
            return settle(body["sessionID"], request: body["id"], key: key)
        case .executionStarted:
            guard !child, let session, let id = OpencodeJSON.text(event["id"]), running[session]?.id != id else { return [] }
            let ended = running[session] == nil ? [] : finish(session, reason: "disconnected", key: key)
            running[session] = Turn(id: id, created: created)
            answer[session] = nil
            return ended + [.event(.turnStarted(session: key(session), turn: id))]
        case .textEnded:
            guard !child, let session else { return [] }
            if let text = OpencodeJSON.text(body["text"]) { answer[session] = Self.bounded(text) }
            return []
        case .executionSucceeded:
            guard let session else { return [] }
            return finish(session, reason: "complete", key: key)
        case .executionInterrupted:
            guard let session else { return [] }
            return finish(session, reason: "aborted", key: key)
        case .executionFailed:
            guard let session else { return [] }
            return finish(session, reason: "error", key: key)
        case .inboxEnqueued:
            guard !child, let session else { return [] }
            guard let inbox = OpencodeJSON.text(body["inboxID"]), let item = body["item"] as? [String: Any], item["type"] as? String == "user"
            else { return [] }
            guard !Self.isOurs(inbox) else { return [] }
            let text = (item["payload"] as? [String: Any])?["text"] as? String ?? ""
            pending.append((session, inbox, AgentPromptDigest.of(text)))
            if pending.count > Self.pendingLimit { pending.removeFirst(pending.count - Self.pendingLimit) }
            return [.event(.typed(session: key(session)))]
        case .inboxDelivered:
            guard !child, let session, let inbox = OpencodeJSON.text(body["inboxID"]) else { return [] }
            let digest = pending.firstIndex { $0.session == session && $0.inbox == inbox }.map { pending.remove(at: $0).digest }
            let ours = Self.isOurs(inbox)
            var changes: [OpencodeChange] = []
            if running[session] == nil {
                guard let id = OpencodeJSON.text(event["id"]) else { return [] }
                running[session] = Turn(id: id, created: created)
                changes.append(.event(.turnStarted(session: key(session), turn: id, prompt: digest)))
            } else if let digest, let id = running[session]?.id {
                changes.append(.event(.turnStarted(session: key(session), turn: id, prompt: digest)))
            }
            if ours, let id = running[session]?.id { changes.append(.delivered(session: session, message: inbox, turn: id)) }
            return changes
        }
    }

    public mutating func finish(_ session: String, reason: String, key: (String) -> String) -> [OpencodeChange] {
        let said = reason == "complete" ? answer[session] ?? "" : ""
        let id = running.removeValue(forKey: session)?.id
        answer[session] = nil
        let wasAsking = open.removeValue(forKey: session) != nil
        if let root = parents[session] { return wasAsking ? [waiting(root, key: key)] : [] }
        let ended = id.map { [OpencodeChange.event(.turnComplete(session: key(session), reason: reason, answer: said, turn: $0))] } ?? []
        return wasAsking ? ended + [waiting(session, key: key)] : ended.isEmpty ? [.listing] : ended
    }

    private func waiting(_ root: String, key: (String) -> String) -> OpencodeChange {
        .event(.waiting(session: key(root), prompt: asking(root)))
    }

    private mutating func ask(_ session: String, _ asked: Request, key: (String) -> String) -> [OpencodeChange] {
        var request = asked
        request.prompt.said = Self.clean(answer[session], limit: Self.detailLimit)
        open[session, default: []].removeAll { $0.id == request.id }
        open[session, default: []].append(request)
        return [waiting(parents[session] ?? session, key: key)]
    }

    private mutating func settle(_ session: Any?, request: Any?, key: (String) -> String) -> [OpencodeChange] {
        guard let session = OpencodeJSON.text(session), let id = OpencodeJSON.text(request) else { return [] }
        open[session]?.removeAll { $0.id == id }
        if open[session]?.isEmpty == true { open[session] = nil }
        return [waiting(parents[session] ?? session, key: key)]
    }

    private static func listed(_ data: Data) -> [[String: Any]]? {
        (OpencodeJSON.object(data)?["data"] as? [Any])?.compactMap { $0 as? [String: Any] }
    }

    private static func permission(_ body: [String: Any]) -> (String, Request)? {
        guard let id = OpencodeJSON.text(body["id"]), let session = OpencodeJSON.text(body["sessionID"]) else { return nil }
        let resources = (body["resources"] as? [Any])?.compactMap { $0 as? String }.joined(separator: "\n")
        let prompt = AgentPrompt(
            kind: "confirm", tool: clean(body["action"], limit: titleLimit), detail: clean(resources, limit: detailLimit))
        return (session, Request(id: id, prompt: prompt))
    }

    private static func form(_ form: [String: Any]) -> (String, Request)? {
        guard let id = OpencodeJSON.text(form["id"]), let session = OpencodeJSON.text(form["sessionID"]) else { return nil }
        var title = clean(form["title"], limit: titleLimit)
        if (form["metadata"] as? [String: Any])?["kind"] as? String == "question",
           let first = (form["fields"] as? [Any])?.first as? [String: Any] {
            title = clean(first["description"], limit: titleLimit) ?? clean(first["title"], limit: titleLimit) ?? title
        }
        return (session, Request(id: id, prompt: AgentPrompt(kind: "select", title: title)))
    }

    private static func bounded(_ text: String) -> String {
        guard text.count > answerLimit else { return text }
        let gap = "\n[\u{2026}]\n"
        let head = answerLimit / 3
        return text.prefix(head) + gap + text.suffix(answerLimit - head - gap.count)
    }

    private static func clean(_ value: Any?, limit: Int) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(limit))
    }
}
