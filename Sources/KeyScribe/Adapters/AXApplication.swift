import ApplicationServices
import Foundation

enum AXApplication {
    nonisolated static func element(_ pid: pid_t) -> AXUIElement? {
        guard pid != getpid() || Thread.isMainThread else {
            Log.context.error("refused an accessibility request to our own process off the main thread")
            return nil
        }
        return AXUIElementCreateApplication(pid)
    }

    @MainActor static func onMain(_ pid: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(pid)
    }

    @MainActor static func read<T: Sendable>(_ pid: pid_t, _ body: @escaping @Sendable () -> T) async -> T {
        pid == getpid() ? body() : await Task.detached(operation: body).value
    }
}
