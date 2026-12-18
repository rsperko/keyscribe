import Foundation
import Synchronization

enum ScratchDefaults {
    private static let suites = Mutex<[String]>([])

    private static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-scratch-defaults-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        atexit { ScratchDefaults.removeAll() }
        return folder
    }()

    static func make() -> UserDefaults {
        let suite = folder.appendingPathComponent(UUID().uuidString).path
        suites.withLock { $0.append(suite) }
        return UserDefaults(suiteName: suite)!
    }

    private static func removeAll() {
        for suite in suites.withLock({ $0 }) {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        try? FileManager.default.removeItem(at: folder)
    }
}
