import Testing
@testable import KeyScribeKit

struct AgentHostCommandTests {
    static let listed = ["compact", "add-dir", "release_notes"]

    static func take(_ text: String, _ stages: [any PipelineStage] = []) -> TakeText {
        TakeText(text, pipeline: Pipeline(stages), trimsTrailingPunctuation: false)
    }

    @Test(arguments: [
        ("slash compact", "compact"),
        ("Slash compact.", "compact"),
        ("SLASH COMPACT", "compact"),
        ("Slash, compact.", "compact"),
        ("/compact", "compact"),
        ("/Compact.", "compact"),
        ("  slash   compact  ", "compact"),
        ("slash add dir", "add-dir"),
        ("slash add-dir", "add-dir"),
        ("slash adddir", "add-dir"),
        ("/add_dir", "add-dir"),
        ("slash release notes", "release_notes"),
        ("slash release-notes?", "release_notes"),
        ("/ compact", "compact"),
        ("/ Compact.", "compact"),
    ])
    func theWholeTakeNamingAListedCommandRunsIt(text: String, name: String) {
        #expect(AgentHostCommand.match(Self.take(text), listed: Self.listed) == .run(name))
    }

    @Test(arguments: [
        ("slash compact the conversation", "compact"),
        ("Slash compact, keep the plan.", "compact"),
        ("/compact focus on the tests", "compact"),
        ("slash add dir tests", "add-dir"),
        ("slash compact ion", "compact"),
    ])
    func moreWordsAfterAListedCommandAreRefusedNotSent(text: String, name: String) {
        #expect(AgentHostCommand.match(Self.take(text), listed: Self.listed) == .extraWords(name))
    }

    @Test(arguments: [
        "slash clear",
        "slash",
        "/",
        "slash compacts",
        "slash compacted",
        "slash compaction",
        "slash come pact",
        "compact",
        "please slash compact",
        "run slash compact",
        "tell docs slash compact",
        "slash dot compact",
        "slashed compact",
        "slash, slash compact",
        "/usr/bin/compact",
        "/compact/notes",
        "~/compact",
        "src/compact",
        "/Users/me/src/compact",
        "open /compact.swift",
        "compact the conversation",
        "run the unit tests",
        "slash add",
        "slash add directory",
    ])
    func anythingElseIsAnOrdinaryTake(text: String) {
        #expect(AgentHostCommand.match(Self.take(text), listed: Self.listed) == nil)
    }

    @Test func aNameTheConversationDoesNotListIsAnOrdinaryTake() {
        #expect(AgentHostCommand.match(Self.take("slash compact"), listed: ["clear"]) == nil)
        #expect(AgentHostCommand.match(Self.take("slash compact"), listed: []) == nil)
    }

    @Test func theLongestListedNameWins() {
        #expect(AgentHostCommand.match(Self.take("slash add dir"), listed: ["add", "add-dir"]) == .run("add-dir"))
        #expect(AgentHostCommand.match(Self.take("slash add docs"), listed: ["add", "add-dir"]) == .extraWords("add"))
    }

    @Test func aReplacementRuleCanRepairAMisheardCommand() {
        let rule = ReplacementRule(heard: "slash compost", replace: "slash compact", isRegex: false)
        #expect(AgentHostCommand.match(Self.take("Slash compost.", [ReplacementsStage(rules: [rule])]), listed: Self.listed) == .run("compact"))
    }

    @Test func aRuleThatTurnsSlashIntoTheCharacterStillRunsTheCommand() {
        let rule = ReplacementRule(heard: "slash", replace: "/", isRegex: false)
        #expect(AgentHostCommand.match(Self.take("slash compact", [ReplacementsStage(rules: [rule])]), listed: Self.listed) == .run("compact"))
        #expect(AgentHostCommand.isSlashForm(Self.take("/")) == false)
    }

    @Test func namesThatSayTheSameCommandAreListedOnce() {
        #expect(AgentHostCommand.listed(names: ["compact", "add_dir", "add-dir", "compact"]) == ["add-dir", "compact"])
    }

    @Test func aWholeTakeReplacementToTheCommandRunsIt() {
        let rule = ReplacementRule(heard: "squash it", replace: "/compact", isRegex: false)
        #expect(AgentHostCommand.match(Self.take("squash it", [ReplacementsStage(rules: [rule])]), listed: Self.listed) == .run("compact"))
    }

    @Test func aDictionaryTermCanRepairAMisheardCommand() {
        #expect(AgentHostCommand.match(Self.take("slash compakt", [FuzzyStage(terms: ["compact"])]), listed: Self.listed) == .run("compact"))
    }

    @Test func aNearMissTheDictionaryDoesNotKnowStaysOrdinary() {
        #expect(AgentHostCommand.match(Self.take("slash compakt"), listed: Self.listed) == nil)
        #expect(AgentHostCommand.match(Self.take("slash impact", [FuzzyStage(terms: ["compact"])]), listed: Self.listed) == nil)
    }

    @Test func aVerbatimSpanNeverBecomesACommand() {
        let verbatim = TokenizingStage.verbatim()
        #expect(AgentHostCommand.match(Self.take("begin verbatim slash compact end verbatim", [verbatim]), listed: Self.listed) == nil)
        #expect(AgentHostCommand.match(Self.take("slash begin verbatim compact end verbatim", [verbatim]), listed: Self.listed) == nil)
        #expect(AgentHostCommand.match(Self.take("slash compact begin verbatim notes end verbatim", [verbatim]), listed: Self.listed) == nil)
    }

    @Test func theCommandsAConnectorListsAreItsCommandFeatures() {
        #expect(AgentHostCommand.listed(in: ["box", "command:compact", "merge", "command:add-dir", "command:", "commands"]) == ["add-dir", "compact"])
        #expect(AgentHostCommand.listed(in: ["box", "merge"]).isEmpty)
        #expect(AgentHostCommand.listed(names: ["compact", "clear", "", "add dir", "/x"]) == ["clear", "compact"])
    }

    @Test(arguments: [
        ("slash compact", true), ("Slash, clear.", true), ("/compact", true), ("slash release notes now", true),
        ("slash", false), ("/", false), ("/usr/bin/compact", false), ("~/compact", false), ("tell docs slash compact", false),
        ("run the unit tests", false), ("slashed compact", false),
    ])
    func aTakeShapedLikeAHostCommandIsKnownWithoutTheCommandList(text: String, shaped: Bool) {
        #expect(AgentHostCommand.isSlashForm(Self.take(text)) == shaped)
    }

    @Test func aVerbatimSpanIsNeverShapedLikeAHostCommand() {
        #expect(!AgentHostCommand.isSlashForm(Self.take("slash begin verbatim compact end verbatim", [TokenizingStage.verbatim()])))
    }

    @Test func theSpokenFormNamesTheCommand() {
        #expect(AgentHostCommand.spoken("compact") == "slash compact")
        #expect(AgentHostCommand.spoken("add-dir") == "slash add dir")
        #expect(AgentHostCommand.typed("compact") == "/compact")
    }
}
