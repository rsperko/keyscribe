import CoreFoundation
import Foundation

extension AgentKind {
    public static let copilot = AgentKind(
        id: "copilot", displayName: "GitHub Copilot", connectorName: "GitHub Copilot connector", resumeCommand: "copilot --resume",
        symbol: AgentSymbol(glyph: "C", artwork: "copilot"))
}

extension AgentProcesses.Rule {
    public static let copilot = AgentProcesses.Rule(
        agent: AgentKind.copilot.id, command: "copilot", packages: ["/@github/copilot/"], anyVersionName: false,
        setupVariable: "COPILOT_HOME", defaultSetup: "~/.copilot", needsTerminal: true)
}

public enum CopilotCLI {
    public static let minimumVersion = [1, 0, 129]

    public static func version(in output: String) -> [Int]? {
        let prefix = "GitHub Copilot CLI "
        let first = output.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let word = first.hasPrefix(prefix) ? first.dropFirst(prefix.count) : first[...]
        let number = word.hasSuffix(".") ? word.dropLast() : word
        let parts = number.split(separator: ".", omittingEmptySubsequences: false)
        let parsed = parts.compactMap { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        return parts.count == 3 && parsed.count == 3 ? parsed : nil
    }

    public struct Settings: Sendable {
        public let experimental: Bool
        public let extensionsOff: Bool
        public let connectorOff: Bool
    }

    public static func readSettings(_ output: String, folderName: String) -> Settings? {
        guard let answer = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any],
              let experimental = flag(answer["experimental"], default: false),
              let extensions = (answer["extensions"] ?? [:]) as? [String: Any],
              let enabled = flag(extensions["enabled"], default: true),
              let disabled = (extensions["disabledExtensions"] ?? []) as? [String]
        else { return nil }
        return Settings(experimental: experimental, extensionsOff: !enabled, connectorOff: disabled.contains("user:\(folderName)"))
    }

    private static func flag(_ value: Any?, default fallback: Bool) -> Bool? {
        guard let value else { return fallback }
        guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
        return flag.boolValue
    }
}
