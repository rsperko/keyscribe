import Foundation
import KeyScribeKit
import os

@MainActor
final class TakeRewrite {
    struct Finished {
        let ending: RewriteRecord.Ending
        let milliseconds: Double?
        let modelOutput: String?
    }

    struct Result {
        let text: String
        let finished: Finished?
    }

    private let log = Logger(subsystem: "com.keyscribe.app", category: "dictation")
    private let client: any LLMClient
    private let permits: @Sendable (Connection) -> Bool
    private let hud: HUDChannel
    var deadlineSecondsOverride: Double?

    init(client: any LLMClient, permits: @escaping @Sendable (Connection) -> Bool, hud: HUDChannel) {
        self.client = client
        self.permits = permits
        self.hud = hud
    }

    func rewrite(
        _ take: TakeText, localText: String, mode: Mode, connection: Connection, instructionTokens: [String] = [],
        request build: () async -> RewriteRequestBuilder.Assembled,
        requestReady: (RewriteRecord.Request) -> Void, presentsHUD: Bool = true
    ) async -> Result {
        if let refusal = RewriteService.refusal(of: connection, permits: permits, reply: mode.reply) {
            log.notice("rewrite not requested: \(refusal, privacy: .public)")
            return Result(text: localText, finished: .init(
                ending: .fellBack(reason: refusal, received: nil, cutOff: false), milliseconds: nil, modelOutput: nil))
        }
        if mode.commands.privacy {
            log.debug("redaction: \(take.payload.issuedTokens.count, privacy: .public) span(s) tokenized before cloud rewrite")
        }
        // Built BEFORE the HUD render so the "shared context" badges reflect what actually crossed — a probe
        // that returned nil must not display "Preceding text shared" (KS-02).
        let request = await build()
        // `.rewriting` holds key focus, so a render after cancel already hid the HUD re-takes it on a machine
        // state that is no longer cancellable, and the panel swallows keystrokes meant for the user's app (X-2).
        if Task.isCancelled { return Result(text: localText, finished: nil) }

        let start = DispatchTime.now()
        requestReady(.init(contextCategories: request.contextCategories, prompt: request.promptForHistory, startedAt: start))
        if presentsHUD {
            hud.present(.rewriting(
                connection: connection.name, mode: mode.name, redacted: mode.commands.privacy,
                contextCategories: request.contextCategories, offerLocalTranscript: false,
                answering: mode.answersAloud))
        }

        let outcome = await RewriteService(
            client: client, permits: permits,
            deadlineSeconds: deadlineSecondsOverride ?? RewriteService.defaultDeadlineSeconds
        ).rewrite(
            payload: take.payload, inputs: request.inputs, connection: request.sized,
            allowedTokens: instructionTokens, prompt: request.prompt, reply: request.inputs.reply)
        if Task.isCancelled { return Result(text: localText, finished: nil) }
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        let gateApproved: String
        let ending: RewriteRecord.Ending
        let modelOutput: String?
        switch outcome {
        case .rewritten(let out, let raw):
            gateApproved = out
            modelOutput = out
            ending = .used(received: raw, reasoning: await client.reasoningOutcome(for: request.sized))
        case .localFallback(let local, let reason, let raw):
            gateApproved = local
            modelOutput = nil
            log.notice("rewrite fell back to local: \(reason ?? "unknown", privacy: .public)")
            ending = .fellBack(reason: reason, received: raw, cutOff: false)
        case .cutOff(let local, let reason, let raw):
            gateApproved = local
            modelOutput = nil
            log.notice("rewrite fell back to local: \(reason, privacy: .public)")
            ending = .fellBack(reason: reason, received: raw, cutOff: true)
        }
        if Task.isCancelled { return Result(text: localText, finished: nil) }
        return Result(text: take.finish(gateApproved), finished: .init(ending: ending, milliseconds: milliseconds, modelOutput: modelOutput))
    }
}
