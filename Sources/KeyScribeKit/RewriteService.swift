import Foundation

// The seam to a BYOK provider. The concrete network client (provider over HTTP, key fetched from Keychain by
// the connection's key_ref) is an app-side adapter; the orchestration below is provider-agnostic and testable.
public protocol LLMClient: Sendable {
    func complete(system: String, user: String, connection: Connection) async throws -> String
    // Optional: warm the endpoint's connection during recording so the rewrite doesn't pay setup. No content.
    func preconnect(connection: Connection) async
    // What reasoning setting the service last accepted for this connection, for History and Settings.
    func reasoningOutcome(for connection: Connection) async -> ReasoningOutcome?
}

public extension LLMClient {
    func preconnect(connection: Connection) async {}
    func reasoningOutcome(for connection: Connection) async -> ReasoningOutcome? { nil }
}

public enum RewriteOutcome: Equatable, Sendable {
    // `received` is the provider's raw reply, verbatim and pre-enforcement (before the <content>-echo
    // unwrap and boundary-layout repair) — stored in history so "Show exactly what was received" mirrors
    // "Show exactly what was sent" and model misbehavior stays observable instead of silently corrected.
    // Like the sent prompt, it carries ⟦SN:…⟧ tokens, never their originals.
    case rewritten(String, received: String)
    // `reason` records WHY the rewrite was abandoned (an HTTP error, a missing key, a validation failure)
    // so the fallback is diagnosable instead of silent. It is persisted to history and logged publicly, so
    // it must never carry raw provider bodies or command stderr — a user-supplied token command can print a
    // credential and a compatible endpoint can echo request content back (KS-07). Client errors are
    // sanitized through `RewriteFailureReporting`; anything that does not opt in is reported generically
    // rather than trusted. `received` is the last reply the provider returned before the fallback (the
    // evidence for `reason`); nil when the call itself failed.
    case localFallback(localText: String, reason: String?, received: String?)
    case cutOff(localText: String, reason: String, received: String?)
}

// An error that can name itself in persisted history and public logs. Conformance is an assertion that
// `rewriteFailureReason` is a stable, sanitized string built only from the error's own structure (a status
// code, an exit code) — never from a response body, stderr, or anything else an untrusted process or
// endpoint controls. Default-deny: RewriteService reports a non-conforming error generically instead of
// reaching for `localizedDescription`, so a new error type cannot leak by omission.
public protocol RewriteFailureReporting: Error {
    var rewriteFailureReason: String { get }
    var cutOffAtLimit: Bool { get }
}

public extension RewriteFailureReporting {
    var cutOffAtLimit: Bool { false }
}

// Orchestrates one optional rewrite (design.md §4.2, prompt_design.md): assemble the prompt, call the
// provider, run the hard validation gate; on a gate failure retry once with a stricter prompt; on a second
// failure — or any client error (offline / no key) — fall back to local un-rewritten text. Never inserts
// partially-restored text.
public actor RewriteService {
    private let client: LLMClient
    // Whether the build will talk to this connection at all. A connection the catalog refuses never reaches
    // the client, so a hand-edited connections.toml naming an endpoint the build does not offer cannot send
    // content anywhere.
    private let permits: @Sendable (Connection) -> Bool
    private static let strictReminder =
        "IMPORTANT: Return ONLY the transformed text and reproduce every ⟦SN:…⟧ token verbatim, exactly once."
    private static let strictAnswerReminder =
        "IMPORTANT: Return ONLY the spoken answer. Copy any ⟦SN:…⟧ marker you use verbatim, and never invent one."

    // Covers the whole rewrite — every attempt and retry — so a slow model may finish while a hung
    // endpoint cannot hold the dictation forever. Waiting less is the user's call, via the HUD.
    public static let defaultDeadlineSeconds: Double = 300
    private let deadlineSeconds: Double

    public init(
        client: LLMClient, permits: @escaping @Sendable (Connection) -> Bool,
        deadlineSeconds: Double = RewriteService.defaultDeadlineSeconds
    ) {
        self.client = client
        self.permits = permits
        self.deadlineSeconds = deadlineSeconds
    }

    public static func deadlineReason(seconds: Double) -> String {
        let limit = seconds >= 60 ? "\(Int((seconds / 60).rounded()))-minute" : "\(Int(seconds.rounded()))-second"
        return "The rewrite took longer than the \(limit) limit, so your local version was kept."
    }

    public static func answerDeadlineReason(seconds: Double) -> String {
        let limit = seconds >= 60 ? "\(Int((seconds / 60).rounded()))-minute" : "\(Int(seconds.rounded()))-second"
        return "The answer took longer than the \(limit) limit."
    }

    static let cancelledReason = "The rewrite was cancelled."

    // Kept for callers written before the policy became an argument. It applies the build's own catalog rather
    // than allowing everything, so such a call can only be as strict as the build, never looser.
    @available(*, deprecated, message: "Pass the build's policy explicitly: RewriteService(client:permits:)")
    public init(client: LLMClient) {
        self.init(client: client, permits: AIServiceCatalog.permits)
    }

    static let genericFailureReason = "The AI service could not be reached."

    public static func sanitizedReason(for error: Error) -> String {
        if let transport = error as? URLError { return URLError(transport.code).localizedDescription }
        return (error as? RewriteFailureReporting)?.rewriteFailureReason ?? genericFailureReason
    }

    public static func refusal(
        of connection: Connection, permits: (Connection) -> Bool, reply: ReplyKind
    ) -> String? {
        let refusal: String
        if !permits(connection) {
            refusal = "This AI service isn't available in this app"
        } else if connection.lacksRewriteModel {
            refusal = "This AI service has no rewrite model"
        } else {
            return nil
        }
        return refusal + (reply == .answer ? "." : ", so your local version was kept.")
    }

    public func rewrite(
        payload: TokenizedPayload, inputs: PromptInputs, connection: Connection,
        allowedTokens: [String] = [], prompt: RewritePrompt? = nil, reply: ReplyKind = .rewrite
    ) async -> RewriteOutcome {
        // Tokens and fallback text both come from the sealed payload. On failure, fall back to tokenized
        // text; the caller's restore pass unwinds it. `allowedTokens` are minted outside payload.text
        // (selection-mode instruction redaction) — never required.
        let localText = payload.text
        if let refusal = Self.refusal(of: connection, permits: permits, reply: reply) {
            return .localFallback(localText: localText, reason: refusal, received: nil)
        }
        let base = prompt ?? PromptAssembler.assemble(inputs)
        let required = payload.issuedTokens.filter { payload.text.contains($0) }
        let received = ReceivedReply()
        do {
            return try await runWithDeadline(seconds: deadlineSeconds) { [client] in
                await Self.attempts(
                    client: client, base: base, inputs: inputs, connection: connection, localText: localText,
                    required: required, allowedTokens: allowedTokens, reply: reply, received: received)
            }
        } catch is DeadlineExceeded {
            let reason = reply == .answer
                ? Self.answerDeadlineReason(seconds: deadlineSeconds) : Self.deadlineReason(seconds: deadlineSeconds)
            return .localFallback(localText: localText, reason: reason, received: received.value)
        } catch {
            return .localFallback(localText: localText, reason: Self.cancelledReason, received: received.value)
        }
    }

    private static func attempts(
        client: LLMClient, base: RewritePrompt, inputs: PromptInputs, connection: Connection, localText: String,
        required: [String], allowedTokens: [String], reply: ReplyKind, received: ReceivedReply
    ) async -> RewriteOutcome {
        var attempt = 0
        var lastReceived: String?
        while true {
            let reminder = reply == .answer ? Self.strictAnswerReminder : Self.strictReminder
            let system = attempt == 0 ? base.system : base.system + "\n" + reminder
            let output: String
            do {
                output = try await client.complete(system: system, user: base.user, connection: connection)
            } catch {
                if (error as? RewriteFailureReporting)?.cutOffAtLimit == true {
                    return .cutOff(localText: localText, reason: Self.sanitizedReason(for: error), received: lastReceived)
                }
                return .localFallback(
                    localText: localText, reason: Self.sanitizedReason(for: error), received: lastReceived)
            }
            lastReceived = output
            received.value = output
            // Unwrap a whole-output <content> echo BEFORE the gate, so an echo whose inside is empty
            // fails the gate (→ stricter retry) instead of inserting nothing.
            let candidate = PromptAssembler.unwrappingContentEcho(output, sentContent: inputs.content)
            switch ValidationGate.check(
                output: candidate, issuedTokens: required, allowedTokens: allowedTokens, reply: reply
            ) {
            case .pass:
                if reply == .answer {
                    return .rewritten(candidate.trimmingCharacters(in: .whitespacesAndNewlines), received: output)
                }
                return .rewritten(OutputCleanup.preserveBoundaryLayout(from: localText, in: candidate), received: output)
            case .fail:
                guard ValidationGate.recovery(attempt: attempt) == .retryStricter else {
                    return .localFallback(
                        localText: localText,
                        reason: reply == .answer
                            ? "The AI reply changed or invented protected text."
                            : "The AI reply left out or changed protected text, so your local version was kept.",
                        received: lastReceived)
                }
                attempt += 1
            }
        }
    }
}

// The latest provider reply, readable after the deadline abandons the attempts that produced it.
private final class ReceivedReply: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
