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
    public static let newFor: TimeInterval = 24 * 3600
    public static let forgottenAfter: TimeInterval = 30 * 24 * 3600

    public var firstSeen: [String: Date]
    public var dictated: [String: Date]
    public var goneSince: [String: Date]

    public init(firstSeen: [String: Date] = [:], dictated: [String: Date] = [:], goneSince: [String: Date] = [:]) {
        self.firstSeen = firstSeen
        self.dictated = dictated
        self.goneSince = goneSince
    }

    enum CodingKeys: String, CodingKey {
        case firstSeen = "first_seen"
        case dictated
        case goneSince = "gone_since"
    }

    public mutating func notice(listed: Set<String>, at now: Date, known: (String) -> Bool) -> Bool {
        var changed = false
        for id in listed {
            if firstSeen[id] == nil {
                firstSeen[id] = known(id) ? now : now.addingTimeInterval(-Self.newFor)
                changed = true
            }
            if goneSince.removeValue(forKey: id) != nil { changed = true }
        }
        for id in firstSeen.keys where !listed.contains(id) && goneSince[id] == nil {
            goneSince[id] = now
            changed = true
        }
        for (id, gone) in goneSince where now.timeIntervalSince(gone) >= Self.forgottenAfter {
            firstSeen[id] = nil
            dictated[id] = nil
            goneSince[id] = nil
            changed = true
        }
        return changed
    }

    public mutating func dictated(to id: String, at now: Date) {
        dictated[id] = now
        if firstSeen[id] == nil { firstSeen[id] = now }
    }

    public func tier(of id: String, prominence: AgentProminence, now: Date) -> AgentNameTier {
        if prominence.contains(.standing) { return .likely }
        if let last = dictated[id] { return now.timeIntervalSince(last) < Self.dictatedLately ? .likely : .rest }
        if let seen = firstSeen[id], now.timeIntervalSince(seen) < Self.newFor { return .likely }
        return .rest
    }
}
