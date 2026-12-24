import Foundation
import KeyScribeKit

enum PromptRunnerCommand {
    static let flag = "--prompt-runner"

    static var client: HTTPLLMClient { HTTPLLMClient(connectionFailureAdvice: { _ in nil }) }

    static func run(_ args: [String]) async -> Int32 {
        let parsed: PromptRunnerArguments
        do {
            parsed = try PromptRunnerArguments.parse(args)
        } catch {
            fail(String(describing: error))
            return 2
        }
        let out = URL(fileURLWithPath: parsed.out, isDirectory: true)
        if let problem = PromptRunner.outFolderProblem(out) {
            fail(problem)
            return 1
        }
        let evalCase: RewriteEvalCase
        do {
            evalCase = try PromptRunner.decodeCase(Data(contentsOf: URL(fileURLWithPath: parsed.inputs)))
        } catch let error as PromptRunnerError {
            fail(error.description)
            return 1
        } catch {
            fail("could not read \(parsed.inputs): \(error.localizedDescription)")
            return 1
        }
        guard let connection = EvalConnection.resolve(id: parsed.connectionId, report: printError) else { return 1 }
        let built: PromptRunner.Built
        do {
            built = try PromptRunner.build(evalCase, variant: parsed.variant, connection: connection)
        } catch {
            fail(String(describing: error))
            return 1
        }

        let client = Self.client
        var files: [String: Data]
        let body: Data
        do {
            body = try client.initialRequestBody(
                system: built.prompt.system, user: built.prompt.user, connection: built.connection)
            files = [
                "request.json": try PromptRunner.requestJSON(body: body),
                "settings.json": try PromptRunner.settingsJSON(
                    built, body: body, variant: parsed.variant, stage: parsed.stage, resolvedModel: nil),
            ]
        } catch {
            fail(String(describing: error))
            return 1
        }
        if parsed.action == .run {
            let raw: String
            if let replyPath = parsed.reply {
                do {
                    raw = try String(contentsOf: URL(fileURLWithPath: replyPath), encoding: .utf8)
                } catch {
                    fail("could not read \(replyPath): \(error.localizedDescription)")
                    return 1
                }
            } else {
                do {
                    let reply = try await client.reply(
                        system: built.prompt.system, user: built.prompt.user, connection: built.connection)
                    raw = reply.text
                    files["settings.json"] = try PromptRunner.settingsJSON(
                        built, body: body, variant: parsed.variant, stage: parsed.stage, resolvedModel: reply.model)
                } catch {
                    fail(providerFailure(error))
                    return 1
                }
            }
            let staged = PromptRunner.staged(raw, stage: parsed.stage, for: evalCase)
            files["reply.txt"] = Data(staged.utf8)
            files["checks.json"] = PromptRunner.checksJSON(RewriteEvalScoring.score(output: staged, for: evalCase))
        }

        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for (name, data) in files {
                try data.write(to: out.appendingPathComponent(name), options: .atomic)
            }
        } catch {
            fail("could not write \(out.path): \(error.localizedDescription)")
            return 1
        }
        return 0
    }

    static func providerFailure(_ error: Error) -> String {
        if case ProviderTransportError.http(let status, _) = error {
            return "HTTP \(status): \(ProviderTransportError.http(status, body: nil).rewriteFailureReason)"
        }
        if let url = error as? URLError {
            switch url.code {
            case .networkConnectionLost: return "connection reset: \(url.localizedDescription)"
            case .timedOut: return "ETIMEDOUT: \(url.localizedDescription)"
            case .cannotConnectToHost: return "ECONNREFUSED: \(url.localizedDescription)"
            case .dnsLookupFailed: return "EAI_AGAIN: \(url.localizedDescription)"
            default: return url.localizedDescription
            }
        }
        if case ProviderTransportError.unreachable = error {
            return "ETIMEDOUT: \(ProviderTransportError.unreachable.rewriteFailureReason)"
        }
        return RewriteService.sanitizedReason(for: error)
    }

    private static func fail(_ message: String) {
        printError("error: \(message)")
    }

    private static func printError(_ line: String) {
        FileHandle.standardError.write(Data("\(line)\n".utf8))
    }
}
