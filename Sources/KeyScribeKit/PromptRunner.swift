import Foundation

public enum PromptRunnerError: Error, Equatable, CustomStringConvertible {
    case usage(String)
    case unknownVariant(String)
    case badInputs(String)
    case badConnection(String)

    public var description: String {
        switch self {
        case .usage(let detail):
            return "\(detail)\nusage: --prompt-runner [--connection <id>] render|run --inputs FILE --variant V --stage raw|shipped --out DIR [--reply FILE]"
        case .unknownVariant(let id):
            return "unknown variant '\(id)'; known: \(RewriteEvalVariants.all.map(\.id).joined(separator: ", "))"
        case .badInputs(let detail):
            return "bad inputs: \(detail)"
        case .badConnection(let detail):
            return "bad connection: \(detail)"
        }
    }
}

public enum PromptRunnerStage: String, Sendable {
    case raw, shipped
}

public struct PromptRunnerArguments: Equatable, Sendable {
    public enum Action: String, Sendable {
        case render, run
    }

    public var connectionId: String?
    public var action: Action
    public var inputs: String
    public var variant: String
    public var stage: PromptRunnerStage
    public var out: String
    public var reply: String?

    public static func parse(_ args: [String]) throws -> PromptRunnerArguments {
        let valued: Set<String> = ["--connection", "--inputs", "--variant", "--stage", "--out", "--reply"]
        var values: [String: String] = [:]
        var actions: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            if valued.contains(arg) {
                guard i + 1 < args.count else { throw PromptRunnerError.usage("\(arg) needs a value") }
                guard values[arg] == nil else { throw PromptRunnerError.usage("\(arg) given twice") }
                values[arg] = args[i + 1]
                i += 2
            } else if arg.hasPrefix("-") {
                throw PromptRunnerError.usage("unknown flag \(arg)")
            } else {
                actions.append(arg)
                i += 1
            }
        }
        guard actions.count == 1, let action = Action(rawValue: actions[0]) else {
            throw PromptRunnerError.usage("expected one action, render or run")
        }
        for flag in ["--inputs", "--variant", "--stage", "--out"] where values[flag] == nil {
            throw PromptRunnerError.usage("missing \(flag)")
        }
        guard let stage = PromptRunnerStage(rawValue: values["--stage"]!) else {
            throw PromptRunnerError.usage("--stage must be raw or shipped")
        }
        if values["--reply"] != nil, action != .run {
            throw PromptRunnerError.usage("--reply only goes with run")
        }
        return PromptRunnerArguments(
            connectionId: values["--connection"], action: action, inputs: values["--inputs"]!,
            variant: values["--variant"]!, stage: stage, out: values["--out"]!, reply: values["--reply"])
    }
}

public enum PromptRunner {
    public static let outputFiles = ["request.json", "settings.json", "reply.txt", "checks.json"]

    public static func outFolderProblem(_ folder: URL) -> String? {
        var isFolder: ObjCBool = false
        if (try? FileManager.default.attributesOfItem(atPath: folder.path)) != nil,
           !FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) || !isFolder.boolValue {
            return "\(folder.path) is not a folder"
        }
        let held = outputFiles.filter { (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($0).path)) != nil }
        guard !held.isEmpty else { return nil }
        return "\(folder.path) already holds \(held.joined(separator: ", ")); give each run its own --out folder"
    }

    public struct Built: Sendable {
        public let prompt: RewritePrompt
        public let connection: Connection
    }

    public static func decodeCase(_ data: Data) throws -> RewriteEvalCase {
        let root: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw PromptRunnerError.badInputs("expected a JSON object")
            }
            root = object
        } catch let error as PromptRunnerError {
            throw error
        } catch {
            throw PromptRunnerError.badInputs("not JSON: \(error.localizedDescription)")
        }
        let inputs = root["inputs"] as? [String: Any] ?? [:]
        let checks = root["checks"] as? [String: Any] ?? [:]
        try requireKnown(inputs, Inputs.CodingKeys.allCases.map(\.rawValue), in: "inputs")
        try requireKnown(checks, Checks.CodingKeys.allCases.map(\.rawValue), in: "checks")
        try requireKnown(inputs["field"] as? [String: Any] ?? [:], ["singleLine", "plainText"], in: "inputs.field")
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            throw PromptRunnerError.badInputs(String(describing: error))
        }
        guard let i = file.inputs else { throw PromptRunnerError.badInputs("missing inputs") }
        let c = file.checks
        for (key, patterns) in [("regexAbsent", c?.regexAbsent), ("regexPresent", c?.regexPresent)] {
            if let bad = patterns?.firstIndex(where: { RegexCache.regex($0) == nil }) {
                throw PromptRunnerError.badInputs("checks.\(key)[\(bad)] does not compile")
            }
        }
        if (c?.reference == nil) != (c?.maxWer == nil) {
            throw PromptRunnerError.badInputs("reference and maxWer go together")
        }
        return RewriteEvalCase(
            id: file.case ?? "", tags: [], modePrompt: i.modePrompt, transcript: i.transcript,
            screenTerms: i.screenTerms ?? [], tokens: i.tokens ?? [], locale: i.locale,
            fieldSingleLine: i.field?.singleLine, fieldPlainText: i.field?.plainText,
            appName: i.appName, precedingText: i.precedingText, selectedText: i.selectedText,
            userName: i.userName, currentDateTime: i.currentDateTime, request: i.request,
            checks: RewriteEvalCase.Checks(
                mustContain: c?.mustContain ?? [], mustNotContain: c?.mustNotContain ?? [],
                regexAbsent: c?.regexAbsent ?? [], regexPresent: c?.regexPresent ?? [],
                maxSentences: c?.maxSentences, reference: c?.reference, maxWer: c?.maxWer))
    }

    public static func build(_ c: RewriteEvalCase, variant: String, connection: Connection) throws -> Built {
        guard let built = RewriteEvalVariants.build(c, variant: variant) else {
            throw PromptRunnerError.unknownVariant(variant)
        }
        var conn = connection
        if let t = RewriteEvalVariants.temperatureOverride(variant: variant) {
            conn.params.temperature = t
        }
        return Built(prompt: PromptAssembler.assemble(built.inputs, options: built.options), connection: conn)
    }

    public static func staged(_ reply: String, stage: PromptRunnerStage, for c: RewriteEvalCase) -> String {
        switch stage {
        case .raw: reply
        case .shipped: PromptAssembler.unwrappingContentEcho(reply, sentContent: c.transcript)
        }
    }

    public static func requestJSON(body: Data) throws -> Data {
        json(try requestObject(body))
    }

    public static func settingsJSON(
        _ built: Built, body: Data, variant: String, stage: PromptRunnerStage, resolvedModel: String?
    ) throws -> Data {
        let conn = built.connection
        var requested = try requestObject(body).filter { !promptKeys.contains($0.key) }
        requested.merge([
            "service": conn.provider.rawValue,
            "model": conn.model,
            "endpoint": try endpoint(for: conn),
            "wire_api": conn.wireAPI.rawValue,
            "variant": variant,
            "stage": stage.rawValue,
        ]) { _, identity in identity }
        var resolved: [String: Any] = [:]
        if let resolvedModel { resolved["model"] = resolvedModel }
        return json(["requested": requested, "resolved": resolved])
    }

    public static func checksJSON(_ results: [RewriteEvalCheckResult]) -> Data {
        json([
            "all": results.allSatisfy(\.passed),
            "checks": results.map { ["name": $0.kind.rawValue, "passed": $0.passed, "detail": $0.detail] },
        ])
    }

    public static func endpoint(for connection: Connection) throws -> String {
        if let base = connection.baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            guard let parts = URLComponents(string: base), parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil
            else { throw PromptRunnerError.badConnection("the base URL carries credentials, a query or a fragment") }
            return base.hasSuffix("/") ? String(base.dropLast()) : base
        }
        switch connection.provider {
        case .openai: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openaiCompatible: return ""
        }
    }

    private static let promptKeys: Set<String> = [
        "messages", "system", "instructions", "input", "contents", "systemInstruction",
    ]

    private static func requestObject(_ body: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw PromptRunnerError.badConnection("the request body is not a JSON object")
        }
        return object
    }

    private static func shortestNumbers(_ value: Any) -> Any {
        switch value {
        case let object as [String: Any]:
            return object.mapValues(shortestNumbers)
        case let array as [Any]:
            return array.map(shortestNumbers)
        case let number as NSNumber where String(cString: number.objCType) == "d":
            let text = String(number.doubleValue)
            return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) ?? number
        default:
            return value
        }
    }

    private static func json(_ object: [String: Any]) -> Data {
        let data = (try? JSONSerialization.data(
            withJSONObject: shortestNumbers(object), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return data + Data("\n".utf8)
    }

    private static func requireKnown(_ object: [String: Any], _ known: [String], in name: String) throws {
        let unknown = Set(object.keys).subtracting(known).sorted()
        guard unknown.isEmpty else {
            throw PromptRunnerError.badInputs("unknown \(name) keys: \(unknown.joined(separator: ", "))")
        }
    }

    private struct File: Decodable {
        let `case`: String?
        let inputs: Inputs?
        let checks: Checks?
    }

    private struct Inputs: Decodable {
        let transcript: String
        let request: String?
        let modePrompt: String
        let screenTerms: [String]?
        let tokens: [String]?
        let locale: String?
        let field: Field?
        let appName: String?
        let precedingText: String?
        let selectedText: String?
        let userName: String?
        let currentDateTime: String?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case transcript, modePrompt, screenTerms, tokens, locale, field, appName, precedingText
            case selectedText, userName, currentDateTime, request
        }

        struct Field: Decodable {
            let singleLine: Bool?
            let plainText: Bool?
        }
    }

    private struct Checks: Decodable {
        let mustContain: [String]?
        let mustNotContain: [String]?
        let regexAbsent: [String]?
        let regexPresent: [String]?
        let maxSentences: Int?
        let reference: String?
        let maxWer: Double?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case mustContain, mustNotContain, regexAbsent, regexPresent, maxSentences, reference, maxWer
        }
    }
}
