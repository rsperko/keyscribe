import Foundation

enum PageConnectorFiles {
    static let shared = ["keyscribe.ts", "front.ts"]

    static func sources(_ names: [String], in subdirectory: String) -> [String: String]? {
        var found: [String: String] = [:]
        for (name, folder) in names.map({ ($0, subdirectory) }) + shared.map({ ($0, "PageConnector") }) {
            let dot = name.lastIndex(of: ".")!
            guard let text = ConnectorResources.text(
                named: String(name[..<dot]), extension: String(name[name.index(after: dot)...]), subdirectory: folder)
            else { return nil }
            found[name] = text.replacingOccurrences(of: "../PageConnector/", with: "./")
        }
        return found
    }

    static func version(for sources: [String: String]) -> String {
        ConnectorResources.version(for: sources.sorted { $0.key < $1.key }.map { "\($0.key)\n\($0.value)" }.joined(separator: "\n"))
    }

    static func write(_ files: [String: String], to folder: URL, last: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where files[name] == nil {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        for name in files.keys.filter({ $0 != last }).sorted() + [last] {
            guard let text = files[name] else { continue }
            try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
        }
    }
}
