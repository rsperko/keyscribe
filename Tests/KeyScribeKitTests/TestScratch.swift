import Foundation

enum TestScratch {
    static let prefix = "ks-tests-"

    static let folder: URL = {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/tmp")) ?? [] where name.hasPrefix(prefix) {
            guard let pid = pid_t(name.dropFirst(prefix.count)), kill(pid, 0) == -1, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(atPath: "/tmp/\(name)")
        }
        let folder = URL(fileURLWithPath: "/tmp/\(prefix)\(getpid())", isDirectory: true)
        try! FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        atexit { try? FileManager.default.removeItem(at: TestScratch.folder) }
        return folder
    }()
}

extension FileManager {
    var temporaryDirectory: URL { TestScratch.folder }
}

func NSTemporaryDirectory() -> String { TestScratch.folder.path + "/" }
