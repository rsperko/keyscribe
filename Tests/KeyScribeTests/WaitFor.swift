import Foundation

let waitForLimit: Duration = .seconds(60)

@discardableResult
func waitFor(
    within limit: Duration = waitForLimit, isolation: isolated (any Actor)? = #isolation, _ condition: () async -> Bool
) async -> Bool {
    let end = ContinuousClock.now + limit
    while !(await condition()) {
        guard !Task.isCancelled, ContinuousClock.now < end else { return false }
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
