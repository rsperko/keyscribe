import Foundation
import Testing
@testable import KeyScribeKit

struct AgentHostCommandTests {
    static let compact = AgentHostCommand(id: "compact", title: "Compact the conversation", words: ["compact"], native: "/compact", argument: "instructions")
    static let addDir = AgentHostCommand(id: "add-dir", title: "Add a directory", words: ["add dir", "add directory"], native: "/add-dir")
    static let notes = AgentHostCommand(id: "release_notes", title: "Release notes", words: ["release notes"], native: nil)
    static let listed = [compact, addDir, notes]

    static func take(_ text: String, _ stages: [any PipelineStage] = []) -> TakeText {
        TakeText(text, pipeline: Pipeline(stages), trimsTrailingPunctuation: false)
    }

    static func match(_ text: String, _ stages: [any PipelineStage] = [], in commands: [AgentHostCommand] = listed) -> AgentCommandSpeech.Match? {
        AgentCommandSpeech.match(take(text, stages), in: commands)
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
        ("slash add directory", "add-dir"),
        ("/add_dir", "add-dir"),
        ("slash release notes", "release_notes"),
        ("slash release-notes?", "release_notes"),
        ("/ compact", "compact"),
        ("/ Compact.", "compact"),
    ])
    func theWholeTakeSayingACommandsWordsRunsIt(text: String, id: String) {
        #expect(Self.match(text) == .run(Self.listed.first { $0.id == id }!, argument: nil))
    }

    @Test(arguments: [
        ("slash compact focus on the tests", "focus on the tests"),
        ("Slash compact, keep the plan.", "keep the plan"),
        ("/compact Focus on the API!", "Focus on the API!"),
        ("slash compact ion", "ion"),
    ])
    func wordsAfterACommandThatTakesAnArgumentBecomeIt(text: String, argument: String) {
        #expect(Self.match(text) == .run(Self.compact, argument: argument))
    }

    @Test(arguments: [
        ("slash compact keep:\nthe release plan\nthe failing tests", "keep:\nthe release plan\nthe failing tests"),
        ("slash compact keep foo ... bar", "keep foo ... bar"),
        ("slash compact keep A : B", "keep A : B"),
        ("slash compact .env handling stays", ".env handling stays"),
        ("slash compact keep these:", "keep these:"),
        ("slash compact wait for it...", "wait for it..."),
        ("slash compact   keep  two  spaces.", "keep  two  spaces"),
        ("slash compact . keep the plan", "keep the plan"),
        ("slash compact keep the plan .", "keep the plan"),
    ])
    func theArgumentIsCutFromTheTextAsItWasNotRebuilt(text: String, argument: String) {
        #expect(Self.match(text) == .run(Self.compact, argument: argument))
    }

    @Test(arguments: [". slash compact", ", /compact", "- slash compact", ".slash compact", ",/compact", "slash . compact", "slash ? compact"])
    func punctuationBeforeTheLeadWordIsNotACommand(text: String) {
        #expect(Self.match(text) == nil)
        #expect(!AgentCommandSpeech.isCommandForm(Self.take(text)))
    }

    @Test func aTrailingPeriodAloneIsNoArgument() {
        #expect(Self.match("slash compact .") == .run(Self.compact, argument: nil))
    }

    @Test(arguments: [
        ("slash add dir tests", "add-dir"),
        ("slash release notes for today", "release_notes"),
    ])
    func moreWordsAfterACommandThatTakesNoArgumentAreRefusedNotSent(text: String, id: String) {
        #expect(Self.match(text) == .extraWords(Self.listed.first { $0.id == id }!))
    }

    @Test(arguments: [
        "slash clear",
        "slash",
        "/",
        "slash compacts",
        "slash compacted",
        "slash come pact",
        "compact",
        "please slash compact",
        "run compact",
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
        "slash release",
        "slash add . dir",
    ])
    func anythingElseIsAnOrdinaryTake(text: String) {
        #expect(Self.match(text) == nil)
    }

    @Test func aCommandTheConversationDoesNotOfferIsAnOrdinaryTake() {
        #expect(Self.match("slash compact", in: [Self.addDir]) == nil)
        #expect(Self.match("slash compact", in: []) == nil)
    }

    @Test func theLongestMatchingWordsWin() {
        let add = AgentHostCommand(id: "add", title: "Add", words: ["add"], native: "/add")
        #expect(Self.match("slash add dir", in: [add, Self.addDir]) == .run(Self.addDir, argument: nil))
        #expect(Self.match("slash add docs", in: [add, Self.addDir]) == .extraWords(add))
    }

    @Test func theCommandsOwnNameIsNotSpokenUnlessItIsOneOfItsWords() {
        let review = AgentHostCommand(id: "pr-review", title: "Review the pull request", words: ["review"], native: "/review")
        #expect(Self.match("slash review", in: [review]) == .run(review, argument: nil))
        #expect(Self.match("slash pr review", in: [review]) == nil)
    }

    @Test func aReplacementRuleCanRepairAMisheardCommand() {
        let rule = ReplacementRule(heard: "slash compost", replace: "slash compact", isRegex: false)
        #expect(Self.match("Slash compost.", [ReplacementsStage(rules: [rule])]) == .run(Self.compact, argument: nil))
    }

    @Test func aRuleThatTurnsSlashIntoTheCharacterStillRunsTheCommand() {
        let rule = ReplacementRule(heard: "slash", replace: "/", isRegex: false)
        #expect(Self.match("slash compact", [ReplacementsStage(rules: [rule])]) == .run(Self.compact, argument: nil))
        #expect(AgentCommandSpeech.isCommandForm(Self.take("/")) == false)
    }

    @Test func aWholeTakeReplacementToTheCommandRunsIt() {
        let rule = ReplacementRule(heard: "squash it", replace: "/compact", isRegex: false)
        #expect(Self.match("squash it", [ReplacementsStage(rules: [rule])]) == .run(Self.compact, argument: nil))
    }

    @Test func aDictionaryTermCanRepairAMisheardCommand() {
        #expect(Self.match("slash compakt", [FuzzyStage(terms: ["compact"])]) == .run(Self.compact, argument: nil))
    }

    @Test func aNearMissTheDictionaryDoesNotKnowStaysOrdinary() {
        #expect(Self.match("slash compakt") == nil)
        #expect(Self.match("slash impact", [FuzzyStage(terms: ["compact"])]) == nil)
    }

    @Test func aVerbatimSpanNeverBecomesACommandOrItsArgument() {
        let verbatim = TokenizingStage.verbatim()
        #expect(Self.match("begin verbatim slash compact end verbatim", [verbatim]) == nil)
        #expect(Self.match("slash begin verbatim compact end verbatim", [verbatim]) == nil)
        #expect(Self.match("slash compact begin verbatim notes end verbatim", [verbatim]) == nil)
    }

    @Test(arguments: [
        ("slash compact", true), ("Slash, clear.", true), ("/compact", true), ("slash release notes now", true),
        ("slash", false), ("/", false), ("/usr/bin/compact", false), ("~/compact", false), ("tell docs slash compact", false),
        ("run the unit tests", false), ("run compact", false), ("slashed compact", false),
    ])
    func aTakeShapedLikeACommandIsKnownWithoutTheCommandList(text: String, shaped: Bool) {
        #expect(AgentCommandSpeech.isCommandForm(Self.take(text)) == shaped)
    }

    @Test func aVerbatimSpanIsNeverShapedLikeACommand() {
        #expect(!AgentCommandSpeech.isCommandForm(Self.take("slash begin verbatim compact end verbatim", [TokenizingStage.verbatim()])))
    }

    @Test func theSpokenFormIsTheLeadWordAndTheFirstWords() {
        #expect(AgentCommandSpeech.spoken(Self.compact) == "slash compact")
        #expect(AgentCommandSpeech.spoken(Self.addDir) == "slash add dir")
    }

    @Test func aCommandIsShownByTheHostsOwnNameElseItsTitle() {
        #expect(Self.compact.shown == "/compact")
        #expect(Self.notes.shown == "Release notes")
    }

    @Test func declaredCommandsAreCheckedBeforeTheyAreOffered() {
        let declared = [
            Self.notes,
            Self.compact,
            AgentHostCommand(id: "compact", title: "Second compact", words: ["squash"], native: nil),
            AgentHostCommand(id: "squeeze", title: "Squeeze", words: ["compact", "squeeze"], native: nil),
            AgentHostCommand(id: "", title: "No id", words: ["blank"], native: nil),
            AgentHostCommand(id: "Bad Id", title: "Bad id", words: ["bad"], native: nil),
            AgentHostCommand(id: "untitled", title: "  ", words: ["untitled"], native: nil),
            AgentHostCommand(id: "wordless", title: "Wordless", words: ["", "/x", "a b c d e f g"], native: nil),
            AgentHostCommand(id: "long", title: String(repeating: "t", count: 61), words: ["long"], native: nil),
            Self.addDir,
        ]
        let offered = AgentCommandSpeech.usable(declared)
        #expect(offered.map(\.id) == ["add-dir", "compact", "release_notes", "squeeze"])
        #expect(offered.first { $0.id == "compact" }?.title == "Compact the conversation")
        #expect(offered.first { $0.id == "squeeze" }?.words == ["squeeze"])
    }

    @Test func labelsAreStoredTrimmedAndALabelSpanningLinesIsRefused() {
        let padded = AgentHostCommand(id: "a", title: "  Compact  ", words: ["compact"], native: "  /compact\t", argument: " instructions ")
        let offered = AgentCommandSpeech.usable([padded])
        #expect(offered == [AgentHostCommand(id: "a", title: "Compact", words: ["compact"], native: "/compact", argument: "instructions")])
        for broken in [
            AgentHostCommand(id: "b", title: "Two\nlines", words: ["b"], native: nil),
            AgentHostCommand(id: "c", title: "C", words: ["c"], native: "/c\nd"),
            AgentHostCommand(id: "d", title: "D", words: ["d"], native: nil, argument: "one\rtwo"),
        ] {
            #expect(AgentCommandSpeech.usable([broken]).isEmpty)
        }
    }

    @Test func wordsThatSayTheSameThingDifferentlyClash() {
        let first = AgentHostCommand(id: "a", title: "A", words: ["add dir"], native: nil)
        let second = AgentHostCommand(id: "b", title: "B", words: ["add-dir", "adddir", "other"], native: nil)
        #expect(AgentCommandSpeech.usable([second, first]).map(\.words) == [["add dir"], ["other"]])
    }

    @Test func aCommandRoundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(Self.compact)
        #expect(try JSONDecoder().decode(AgentHostCommand.self, from: data) == Self.compact)
        let bare = try JSONDecoder().decode(AgentHostCommand.self, from: Data(#"{"id":"x","title":"X","words":["x"]}"#.utf8))
        #expect(bare == AgentHostCommand(id: "x", title: "X", words: ["x"], native: nil))
    }
}
