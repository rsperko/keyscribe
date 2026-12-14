import Foundation
import KeyScribeKit

enum EvalConnection {
    static func resolve(id: String?, report: (String) -> Void = { print($0) }) -> Connection? {
        let set = ConnectionStore.loadOrDefault(supportDir: KeyScribePaths.supportDir)
        guard !set.connections.isEmpty else {
            report("error: no saved connections (\(ConnectionStore.fileName)); add one in Settings → AI Service")
            return nil
        }
        if let id {
            guard let c = set.connection(id: id) else {
                report("error: no connection '\(id)' — saved: \(set.connections.map(\.id).joined(separator: ", "))")
                return nil
            }
            return usable(c, report: report)
        }
        guard set.connections.count == 1 else {
            report("error: multiple connections saved (\(set.connections.map(\.id).joined(separator: ", "))) — pick one with --connection <id>")
            return nil
        }
        return usable(set.connections[0], report: report)
    }

    private static func usable(_ connection: Connection, report: (String) -> Void) -> Connection? {
        if let issue = connection.configIssue(permits: AIServiceCatalog.permits) {
            report("error: connection '\(connection.id)' cannot be used: \(issue)")
            return nil
        }
        return connection
    }
}
