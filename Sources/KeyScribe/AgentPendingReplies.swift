import KeyScribeKit

@MainActor
final class AgentPendingReplies {
    enum Interrupted<T: Sendable>: Sendable {
        case keepsWaiting
        case ends(uncollected: T, collected: T)

        static func ends(_ value: T) -> Self { .ends(uncollected: value, collected: value) }
    }

    private enum Interruption { case cancel, disconnect }

    private enum Ending {
        case event(AgentEvent)
        case timedOut
        case interrupted(Interruption, withdrawn: Bool)
    }

    private struct Entry {
        let session: String
        let endsOn: Set<Interruption>
        let answer: (Ending) -> (() -> Void)?
        var timer: Task<Void, Never>?
    }

    private var entries: [String: Entry] = [:]
    private var stopped = false
    private let withdraw: (String) -> Bool

    init(withdraw: @escaping (String) -> Bool) {
        self.withdraw = withdraw
    }

    func wait<T: Sendable>(
        for id: String, in session: String, timeout: Duration, timedOut: T, cancelled: Interrupted<T>, disconnected: Interrupted<T>,
        send: () -> Void, read: @escaping (AgentEvent) -> T?
    ) async -> T {
        if stopped { return timedOut }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
                if Task.isCancelled, case .ends(let unsent, _) = cancelled { return continuation.resume(returning: unsent) }
                let answer: (Ending) -> T? = { ending in
                    switch ending {
                    case .event(let event): read(event)
                    case .timedOut: timedOut
                    case .interrupted(let interruption, let withdrawn):
                        switch interruption == .cancel ? cancelled : disconnected {
                        case .keepsWaiting: nil
                        case .ends(let uncollected, let collected): withdrawn ? uncollected : collected
                        }
                    }
                }
                var endsOn = Set<Interruption>()
                if case .ends = cancelled { endsOn.insert(.cancel) }
                if case .ends = disconnected { endsOn.insert(.disconnect) }
                entries[id] = Entry(session: session, endsOn: endsOn) { ending in
                    answer(ending).map { value in { continuation.resume(returning: value) } }
                }
                send()
                guard entries[id] != nil else { return }
                entries[id]?.timer = Task { [weak self] in
                    guard (try? await Task.sleep(for: timeout)) != nil else { return }
                    self?.settle(id, .timedOut)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.interrupt(id, .cancel) }
        }
    }

    func handle(_ event: AgentEvent) -> Bool {
        guard !entries.isEmpty, let id = Self.id(answeredBy: event) else { return false }
        return settle(id, .event(event))
    }

    func withdraw(sessions: Set<String>) {
        for (id, entry) in entries where sessions.contains(entry.session) { interrupt(id, .disconnect) }
    }

    func stop() {
        stopped = true
        for id in Array(entries.keys) { settle(id, .timedOut) }
    }

    private func interrupt(_ id: String, _ interruption: Interruption) {
        guard entries[id]?.endsOn.contains(interruption) == true else { return }
        settle(id, .interrupted(interruption, withdrawn: withdraw(id)))
    }

    @discardableResult
    private func settle(_ id: String, _ ending: Ending) -> Bool {
        guard let entry = entries[id], let resume = entry.answer(ending) else { return false }
        entries[id] = nil
        entry.timer?.cancel()
        resume()
        return true
    }

    private static func id(answeredBy event: AgentEvent) -> String? {
        switch event {
        case .focused(let request), .fronted(let request, _), .renamed(let request), .submitted(let request, _, _), .refused(let request, _, _), .undelivered(let request, _, _, _): request
        case .checked(_, let check, _): check
        default: nil
        }
    }
}
