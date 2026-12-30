import Foundation

public enum RoamAnswers {
    private struct List: Decodable {
        struct Row: Decodable {
            var id: String
            var title: String
            var place: String
            var activeAt: Int?
        }
        var result: [Row]
    }

    public static func listed(_ answer: Data) -> [PageHostConversation]? {
        guard let list = try? JSONDecoder().decode(List.self, from: answer) else { return nil }
        return list.result.map {
            PageHostConversation(
                id: $0.id, handle: $0.title, sidebarTitle: $0.title, folder: "", activeAt: $0.activeAt, workspace: $0.place.isEmpty ? nil : $0.place)
        }
    }

    public static func isChat(_ id: String) -> Bool { UUID(uuidString: id) != nil }

    public static func place(in url: URL) -> String? {
        let parts = url.pathComponents
        guard let start = parts.firstIndex(of: "w") else { return nil }
        return parts[(start + 1)...].prefix(while: isChat).last
    }

    public static func page(port: Int, chat: String, seen: URL?) -> URL? {
        var address = seen.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) } ?? URLComponents(string: "http://127.0.0.1")!
        address.port = port
        address.path = "/at/w/\(chat)"
        address.query = nil
        address.fragment = nil
        return address.url
    }

    private struct Done: Decodable {
        struct Result: Decodable {
            var shown: Bool?
            var renamed: Bool?
        }
        var result: Result
    }

    public static func shown(_ answer: Data) -> Bool? { (try? JSONDecoder().decode(Done.self, from: answer))?.result.shown }
    public static func renamed(_ answer: Data) -> Bool { (try? JSONDecoder().decode(Done.self, from: answer))?.result.renamed == true }

    public enum Plugin: Equatable, Sendable {
        case absent, loaded, off, waiting
    }

    public static func plugin(_ name: String, listed answer: Data) -> Plugin? {
        struct Rows: Decodable {
            struct Row: Decodable {
                var name: String?
                var state: String?
            }
            var plugins: [Row]
        }
        guard let rows = try? JSONDecoder().decode(Rows.self, from: answer) else { return nil }
        guard let row = rows.plugins.first(where: { $0.name == name }) else { return .absent }
        switch row.state {
        case "loaded": return .loaded
        case "off": return .off
        default: return .waiting
        }
    }

    public static func running(_ answer: Data) -> [String]? {
        struct Found: Decodable {
            struct Pi: Decodable {
                var name: String
                var state: String
            }
            var pis: [Pi]
        }
        return (try? JSONDecoder().decode(Found.self, from: answer))?.pis.filter { $0.state == "running" }.map(\.name)
    }

    public static func buildProblem(_ output: String) -> String? {
        let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let at = lines.firstIndex(where: { $0.contains("failed") }) else { return nil }
        return String(lines[at...].prefix(3).joined(separator: " ").prefix(300))
    }
}
