import Foundation

public struct AgentProminence: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let standing = AgentProminence(rawValue: 1)
    public static let hidden = AgentProminence(rawValue: 2)
}

public enum AgentNameTier: Int, Comparable, CaseIterable, Sendable {
    case shown, likely, rest

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct AgentRecency: Codable, Equatable, Sendable {
    public static let dictatedLately: TimeInterval = 3 * 24 * 3600
    public static let usedLately: TimeInterval = 24 * 3600

    public private(set) var dictated: [String: Date]
    public private(set) var used: [String: Date]
    public private(set) var historySeeded: Bool

    public init(dictated: [String: Date] = [:], used: [String: Date] = [:], historySeeded: Bool = false) {
        self.dictated = dictated
        self.used = used
        self.historySeeded = historySeeded
    }

    enum CodingKeys: String, CodingKey {
        case dictated
        case used
        case historySeeded = "history_seeded"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dictated = try container.decodeIfPresent([String: Date].self, forKey: .dictated) ?? [:]
        used = try container.decodeIfPresent([String: Date].self, forKey: .used) ?? [:]
        historySeeded = try container.decodeIfPresent(Bool.self, forKey: .historySeeded) ?? false
    }

    public mutating func dictated(to id: String, at now: Date) {
        dictated[id] = max(dictated[id] ?? now, now)
        prune(at: now)
    }

    public mutating func used(_ id: String, at now: Date) {
        used[id] = max(used[id] ?? now, now)
        prune(at: now)
    }

    @discardableResult
    public mutating func carry(from old: String, to new: String) -> Bool {
        let dictatedAt = dictated.removeValue(forKey: old)
        let usedAt = used.removeValue(forKey: old)
        if let at = dictatedAt, at > dictated[new] ?? .distantPast { dictated[new] = at }
        if let at = usedAt, at > used[new] ?? .distantPast { used[new] = at }
        return dictatedAt != nil || usedAt != nil
    }

    public mutating func seed(dictations: [String: Date], at now: Date) {
        for (id, at) in dictations where at > dictated[id] ?? .distantPast { dictated[id] = at }
        historySeeded = true
        prune(at: now)
    }

    @discardableResult
    public mutating func prune(at now: Date) -> Bool {
        let before = (dictated.count, used.count)
        dictated = dictated.filter { now.timeIntervalSince($0.value) < Self.dictatedLately }
        used = used.filter { now.timeIntervalSince($0.value) < Self.usedLately }
        return before != (dictated.count, used.count)
    }

    public func tier(of id: String, prominence: AgentProminence, now: Date) -> AgentNameTier {
        if prominence.contains(.standing) { return .likely }
        if let last = dictated[id], now.timeIntervalSince(last) < Self.dictatedLately { return .likely }
        if let last = used[id], now.timeIntervalSince(last) < Self.usedLately { return .likely }
        return .rest
    }
}
