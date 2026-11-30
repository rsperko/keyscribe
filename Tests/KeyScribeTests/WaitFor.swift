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
