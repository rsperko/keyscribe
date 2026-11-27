import Foundation
import KeyScribeKit

final class AgentRecencyStore: Sendable {
    static let fileName = "recent.json"
    static let schemaVersion = 1

    private struct File: Codable {
        var schemaVersion: Int
        var recency: AgentRecency

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case recency
        }
    }

    private struct Version: Decodable {
        var schemaVersion: Int
        enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version" }
    }

    let directory: URL
    private let writer = DispatchQueue(label: "com.keyscribe.agents.recent", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    var url: URL { directory.appendingPathComponent(Self.fileName) }

    func load() -> AgentRecency {
        guard let data = try? Data(contentsOf: url) else { return AgentRecency() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let file = try? decoder.decode(File.self, from: data), file.schemaVersion <= Self.schemaVersion else {
            Log.agents.info("\(Self.fileName, privacy: .public) could not be read; conversations are ranked from what is seen from now on")
            return AgentRecency()
        }
        return file.recency
    }

    func save(_ recency: AgentRecency) {
        let url = url
        let directory = directory
        writer.async {
            if let existing = try? Data(contentsOf: url), let version = try? JSONDecoder().decode(Version.self, from: existing),
               version.schemaVersion > Self.schemaVersion {
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .secondsSince1970
            guard let data = try? encoder.encode(File(schemaVersion: Self.schemaVersion, recency: recency)) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    func flush() {
        writer.sync {}
    }
}
