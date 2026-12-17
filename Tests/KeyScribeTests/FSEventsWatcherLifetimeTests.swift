import Foundation
import Testing
@testable import KeyScribeApp

struct FSEventsWatcherLifetimeTests {
    enum Watcher: CaseIterable, Sendable {
        case folder, config
    }

    final class Sentinel: Sendable {}

    final class Observed: @unchecked Sendable {
        weak var sentinel: Sentinel?
    }

    private func watch(_ kind: Watcher, dir: URL, queue: DispatchQueue, observed: Observed) -> AnyObject? {
        let sentinel = Sentinel()
        observed.sentinel = sentinel
        let onChange: @Sendable () -> Void = { _ = sentinel }
        switch kind {
        case .folder: return FolderWatcher(folders: [dir], latency: 0, queue: queue, onChange: onChange)
        case .config: return ConfigWatcher(path: dir.path, queue: queue, onChange: onChange)
        }
    }

    @Test(arguments: Watcher.allCases)
    func aWatcherDroppedWhileItsQueueIsBusyKeepsItsCallbackUntilTheStreamLetsGo(_ kind: Watcher) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ks-lifetime-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = DispatchQueue(label: "ks-lifetime")
        let gate = DispatchSemaphore(value: 0)
        let observed = Observed()
        var watcher = watch(kind, dir: dir, queue: queue, observed: observed)
        #expect(watcher != nil)
        queue.async { gate.wait() }
        watcher = nil
        #expect(observed.sentinel != nil)
        gate.signal()
        #expect(await waitFor { observed.sentinel == nil })
    }
}
