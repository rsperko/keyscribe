import Foundation

let waitForLimit: Duration = .seconds(60)

@discardableResult
func waitFor(
    within limit: Duration = waitForLimit, isolation: isolated (any Actor)? = #isolation, _ condition: () async -> Bool
) async -> Bool {
    let end = SuspendingClock.now + limit
    while !(await condition()) {
        guard !Task.isCancelled, SuspendingClock.now < end else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

@MainActor
func finishes<T>(within limit: Duration = waitForLimit, _ work: @escaping @MainActor () async -> T) async -> T? {
    var result: T?
    let running = Task { @MainActor in result = await work() }
    guard await waitFor(within: limit, { result != nil }) else {
        running.cancel()
        return nil
    }
    return result
}

@MainActor
func finishesOffMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
    await finishes { await Task.detached(operation: work).value }
}

func recordedPID(in file: URL) -> pid_t? {
    guard let contents = try? String(contentsOf: file, encoding: .utf8),
          let pid = pid_t(contents.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return nil }
    return pid
}
