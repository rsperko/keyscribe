import Foundation

public struct RewriteEvalCase: Sendable, Equatable {
    public let id: String
    public let tags: [String]
    public let modePrompt: String
    public let transcript: String
    public let screenTerms: [String]
    public let tokens: [String]
    public let locale: String?
    public let fieldSingleLine: Bool?
    public let fieldPlainText: Bool?
    public let appName: String?
    public let precedingText: String?
    public let selectedText: String?
    public let userName: String?
    public let currentDateTime: String?
    public let checks: Checks

    public struct Checks: Sendable, Equatable {
        public var mustContain: [String]
        public var mustNotContain: [String]
        public var regexAbsent: [String]
        public var reference: String?
        public var maxWer: Double?

        public init(
            mustContain: [String] = [], mustNotContain: [String] = [], regexAbsent: [String] = [],
            reference: String? = nil, maxWer: Double? = nil
        ) {
            self.mustContain = mustContain
            self.mustNotContain = mustNotContain
            self.regexAbsent = regexAbsent
            self.reference = reference
            self.maxWer = maxWer
        }
    }

    public init(
        id: String, tags: [String], modePrompt: String, transcript: String,
        screenTerms: [String], tokens: [String], locale: String?,
        fieldSingleLine: Bool?, fieldPlainText: Bool?,
        appName: String?, precedingText: String?, selectedText: String?, userName: String?,
        currentDateTime: String? = nil, checks: Checks
    ) {
        self.id = id
        self.tags = tags
        self.modePrompt = modePrompt
        self.transcript = transcript
        self.screenTerms = screenTerms
        self.tokens = tokens
        self.locale = locale
        self.fieldSingleLine = fieldSingleLine
        self.fieldPlainText = fieldPlainText
        self.appName = appName
        self.precedingText = precedingText
        self.selectedText = selectedText
        self.userName = userName
        self.currentDateTime = currentDateTime
        self.checks = checks
    }
}
