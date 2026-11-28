import Foundation
import Testing
@testable import KeyScribeKit

struct SpokenResultTests {
    @Test func nothingIsSpokenForAnEmptyReply() {
        #expect(SpokenResult.plan(answer: "  \n", configured: true) == .nothing)
        #expect(SpokenResult.plan(answer: "  \n", configured: false) == .nothing)
    }

    @Test func withoutAServiceAShortReplyIsSpokenAsItIsAndALongerOneSendsTheUserToTheConversation() {
        #expect(SpokenResult.plan(answer: "Done. `make test` passes.", configured: false) == .speak("Done. make test passes."))
        let long = Array(repeating: "word", count: SpokenResult.verbatimWordLimit + 1).joined(separator: " ")
        #expect(SpokenResult.plan(answer: long, configured: false) == .speak("Replied. Open the conversation for the result."))
    }

    @Test(arguments: [
        ("error", "Ended with an error."),
        ("refusal", "Couldn\u{2019}t complete the request."),
        ("unknown", "Replied. Open the conversation for the result."),
        ("max_turns", "Replied. Open the conversation for the result."),
    ])
    func aTurnThatEndedWithoutAReplySaysHowItEnded(reason: String, body: String) {
        #expect(SpokenResult.ending(reason) == body)
    }

    @Test(arguments: ["answer", "complete", "aborted"])
    func aReplyOrAnInterruptionHasNoEndingNotice(reason: String) {
        #expect(SpokenResult.ending(reason) == nil)
    }

    @Test func aShortReplyIsSpokenAsItIsAndALongerOneIsSummarized() {
        #expect(SpokenResult.plan(answer: "Done. The tests pass.", configured: true) == .speak("Done. The tests pass."))
        let long = Array(repeating: "word", count: SpokenResult.verbatimWordLimit + 1).joined(separator: " ")
        #expect(SpokenResult.plan(answer: long, configured: true) == .summarize(long))
        let justShort = Array(repeating: "word", count: SpokenResult.verbatimWordLimit).joined(separator: " ")
        #expect(SpokenResult.plan(answer: justShort, configured: true) == .speak(justShort))
    }

    @Test func theSpokenFormDropsMarkupAndNamesCodeBlocks() {
        let reply = """
        ## Result
        I **fixed** the `parse()` bug and added a test. See [the diff](https://example.com/d/1) or https://example.com/x.
        - one
        - two

        ```swift
        let x = 1
        ```
        | a | b |
        """
        #expect(SpokenResult.spokenForm(reply) == "Result. I fixed the parse() bug and added a test. See the diff or a link. one. two. code block")
    }

    @Test(arguments: [
        ("Posted at www.slashdot.org/published/05721 today.", "Posted at a link today."),
        ("Read slashdot.org/published/05721.", "Read a link."),
        ("See http colon slash slash www dot slashdot dot org slash published 05721 for it.", "See a link for it."),
        ("Open h t t p s colon slash slash example dot com.", "Open a link."),
        ("Saved to /Users/me/src/app/Sources/Config.swift and ~/notes/todo.md.", "Saved to Config.swift and todo.md."),
        ("Use and/or the 3.2 release, see e.g. the docs.", "Use and/or the 3.2 release, see e.g. the docs."),
        ("Fixed importer/retry.rb and Sources/App/Parser.swift over TCP/IP at 1/2.5 speed.", "Fixed retry.rb and Parser.swift over TCP/IP at 1/2.5 speed."),
        ("You opened issue seven seven two one three and assigned it.", "You opened issue and assigned it."),
        ("Published 0 5 7 2 1 today.", "Published today."),
        ("Counted one, two, three and 1 2 3 of them.", "Counted one, two, three and 1 2 3 of them."),
        ("Pull request #1234567 failed its checks.", "Pull request failed its checks."),
        ("Fixed in #42, see the pull request (#1234567).", "Fixed in, see the pull request."),
        ("It is C# 12 and item&#35; stays.", "It is C# 12 and item&#35; stays."),
    ])
    func theSpokenFormNeverReadsOutALinkOrAPath(text: String, spoken: String) {
        #expect(SpokenResult.spokenForm(text) == spoken)
    }

    @Test(arguments: [
        ("Extra\n\n`sleep 20` is still running.", "Extra. sleep 20 is still running."),
        ("Done!\n\nNext step", "Done! Next step"),
        ("Checked:\n\n- the parser\n- the lexer", "Checked: the parser. the lexer."),
        ("one line\nwrapped here", "one line wrapped here"),
        ("Extra\r\n\r\nmore", "Extra. more"),
        ("- still going…\n- done", "still going… done."),
    ])
    func aParagraphBreakOrAListItemIsReadAsTheEndOfASentence(reply: String, spoken: String) {
        #expect(SpokenResult.spokenForm(reply) == spoken)
    }

    @Test func aWholeReplyIsReadWithEveryPointButWithoutItsCodeLinksIdsOrSecrets() {
        let reply = """
        ## Done

        - Fixed the parser in `Sources/App/Parser.swift`.
        - CI fails on lint in #1234567, see https://ci.example.com/run/88.
        - The key sk-abcdefghijklmnopqrstuvwxyz1234 was rotated.

        ```swift
        let x = 1
        ```
        Ask me before merging.
        """
        let read = SpokenResult.readable(reply)
        #expect(read.contains("Fixed the parser in Parser.swift."))
        #expect(read.contains("CI fails on lint in, see a link."))
        #expect(read.contains("code block"))
        #expect(read.contains("Ask me before merging."))
        #expect(read.contains("The key a hidden value was rotated."))
        #expect(!read.contains("#") && !read.contains("let x"))
    }

    @Test func aReplyThatIsMostlyCodeIsSummarizedRatherThanReadAsAFewWords() {
        let code = (1...60).map { "let value\($0) = compute(\($0))" }.joined(separator: "\n")
        let reply = "Here is the change:\n```swift\n\(code)\n```"
        #expect(SpokenResult.plan(answer: reply, configured: true) == .summarize(reply))
    }

    @Test func aShortReplyNeverSpeaksASecretTheRedactionRecognizes() {
        #expect(SpokenResult.plan(answer: "The key is sk-abcdefghijklmnopqrstuvwxyz1234 now.", configured: true) == .speak("The key is a hidden value now."))
    }

    @Test(arguments: [
        ("The 20261122_drop_projects_creator migration failed in pull request 1234567.", "The migration failed in pull request."),
        ("It updated 48,210 rows in 2026 across 1,204 tests.", "It updated 48,210 rows in 2026 across 1,204 tests."),
    ])
    func aSummaryNeverReadsOutAnIdentifierMadeOfManyDigits(summary: String, spoken: String) {
        #expect(SpokenResult.spoken(summary: summary) == spoken)
    }

    @Test func aReplyReadAsWrittenKeepsItsLongNumbersButNotItsIssueNumbers() {
        #expect(SpokenResult.plan(answer: "Processed 120000 rows for #1234567.", configured: true) == .speak("Processed 120000 rows for."))
        #expect(SpokenResult.readable("Processed 120000 rows.") == "Processed 120000 rows.")
    }

    @Test func aWholeReplyReadsATablesRowsInsteadOfDroppingThem() {
        let reply = """
        Jobs:

        | Job | Result |
        |---|---|
        | lint | failed |
        | tests | passed |

        Done.
        """
        #expect(SpokenResult.whole(reply) == "Jobs: Job, Result. lint, failed. tests, passed. Done.")
    }

    @Test func aTableWithWindowsLineEndingsAfterAOneLineFenceIsStillReadRowByRow() {
        let reply = "```make test```\r\n\r\n| Job | Result |\r\n|---|---|\r\n| lint | failed |\r\n"
        #expect(SpokenResult.whole(reply).hasSuffix("Job, Result. lint, failed."))
    }

    @Test func aPipeOutsideATableRowIsLeftAsWritten() {
        let reply = """
        Use `a || b` and pipe it: ls | grep x.

        | Step | State |
        |---|---|
        | build | ok |

        ```
        | not | a table |
        ```
        """
        #expect(SpokenResult.whole(reply) == "Use a || b and pipe it: ls | grep x. Step, State. build, ok. code block")
    }

    @Test func aReplyThatIsOnlyATableIsSummarizedNotDropped() {
        let table = "| Test | Result |\n|---|---|\n| parser | failed |\n| lexer | passed |"
        #expect(SpokenResult.plan(answer: table, configured: true) == .summarize(table))
    }

    @Test func aShortReplyWithCodeIsSpokenInItsSpokenForm() {
        #expect(SpokenResult.plan(answer: "Run `make test` now.", configured: true) == .speak("Run make test now."))
    }

    @Test func boundingKeepsTheOpeningAndTheWholeEnding() {
        let text = String(repeating: "a", count: 100) + String(repeating: "b", count: 100) + String(repeating: "c", count: 100)
        let bounded = SpokenResult.bounded(text, limit: 60)
        #expect(bounded.hasPrefix(String(repeating: "a", count: 20)))
        #expect(bounded.hasSuffix(String(repeating: "c", count: 35)))
        #expect(bounded.contains("[…]"))
        #expect(bounded.count <= 60)
        #expect(SpokenResult.bounded("short", limit: 60) == "short")
    }

    @Test func theRequestRedactsTheReplyAndHiddenValuesAreNeverSpoken() {
        let tokenizer = Tokenizer()
        let request = SpokenResult.request(
            answer: "Set the key to sk-abcdefghijklmnopqrstuvwxyz1234 and rerun.", prompt: "Summarize.", tokenizer: tokenizer)
        #expect(request.system.hasPrefix("Summarize."))
        #expect(request.system.contains("⟦SN:"))
        #expect(!request.user.contains("sk-abcdef"))
        #expect(request.user.contains("⟦SN:REDACT:1⟧"))
        let spoken = SpokenResult.spoken(summary: "It set the key to ⟦SN:REDACT:1⟧ and reran.")
        #expect(spoken == "It set the key to a hidden value and reran.")
        #expect(!spoken.contains("sk-abcdef"))
    }

    @Test func aPromptIsDescribedFromItsTitleAndToolWithSecretsRedacted() {
        let tokenizer = Tokenizer()
        let prompt = AgentPrompt(
            kind: "select", title: "Allow?", tool: "bash", detail: #"{"command":"curl -H 'Authorization: Bearer abcdefghijklmnop1234'"}"#,
            said: "Fetching the release notes.")
        let request = SpokenResult.waitingRequest(prompt, tokenizer: tokenizer)
        #expect(request?.system.hasPrefix(SpokenResult.waitingPrompt) == true)
        #expect(request?.system.contains("⟦SN:") == true)
        #expect(request?.user.contains("Allow?") == true)
        #expect(request?.user.contains("bash") == true)
        #expect(request?.user.contains("Kind: select") == true)
        #expect(request?.user.contains("Fetching the release notes.") == true)
        #expect(request?.user.contains("abcdefghijklmnop1234") == false)
        #expect(SpokenResult.waitingRequest(AgentPrompt(title: "Which database?"), tokenizer: Tokenizer())?.system == SpokenResult.waitingPrompt)
        #expect(SpokenResult.waitingRequest(AgentPrompt(), tokenizer: Tokenizer()) == nil)
        #expect(SpokenResult.waitingRequest(AgentPrompt(title: "  "), tokenizer: Tokenizer()) == nil)
        #expect(SpokenResult.waitingRequest(AgentPrompt(kind: "custom"), tokenizer: Tokenizer()) == nil)
        #expect(SpokenResult.waitingPrompt.contains("unrelated"))
    }

    @Test func theCueNamesTheRequestOnlyWhenTheReplyCameRightAfterIt() {
        let asked = "Yes to all four."
        let mine = AgentPromptDigest.of(asked)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: mine), asked: asked) == .request(asked))
        #expect(SpokenResult.cause(after: AgentTurnInput(from: .other, prompt: mine), asked: asked) == .request(asked))
        #expect(SpokenResult.cause(after: AgentTurnInput(from: .agent, prompt: AgentPromptDigest.of("Found it.")), asked: asked)
            == .sender(.agent))
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: AgentPromptDigest.of("typed later")), asked: asked) == nil)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: mine), asked: nil) == nil)
        #expect(SpokenResult.cause(after: nil, asked: asked) == nil)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: .task, prompt: nil), asked: nil) == .sender(.task))
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: mine), asked: asked, named: false) == .request(asked, named: false))
    }

    @Test func aRequestTheListenerHasNotMovedOnFromIsNamedOnlyWhenOtherRepliesWait() {
        let fresh = SpokenResult.Cause.request("Yes to all four.", named: false)
        #expect(fresh.asked() == nil)
        #expect(fresh.asked(naming: true) == "Yes to all four.")
        #expect(SpokenResult.Cause.request("Yes to all four.").asked() == "Yes to all four.")
        #expect(SpokenResult.Cause.sender(.agent).asked(naming: true) == nil)
    }

    @Test func theCueNamesTheRequestWhenItIsTheLastMessageTheTurnTook() {
        let asked = "also reply with two"
        let first = AgentPromptDigest.of("reply with one")
        let mine = AgentPromptDigest.of(asked)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: first, accepted: [.init(digest: first, at: nil), .init(digest: mine, at: nil)]), asked: asked) == .request(asked))
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: nil, accepted: [.init(digest: mine, at: nil), .init(digest: first, at: nil)]), asked: asked) == nil)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: mine, accepted: [.init(digest: first, at: nil)]), asked: asked) == nil)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: mine, accepted: []), asked: asked) == nil)
    }

    @Test func aNoteTheHostAddedAfterTheRequestLeavesTheReplyTheRequests() {
        let asked = "name three fruits"
        let mine = AgentPromptDigest.of(asked)
        let note = AgentAcceptedMessage(digest: AgentPromptDigest.of("[bb system] child completed"), at: nil, fromHost: true)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: .other, prompt: nil, accepted: [.init(digest: mine, at: nil), note]), asked: asked) == .request(asked))
        #expect(SpokenResult.cause(after: AgentTurnInput(from: .other, prompt: nil, accepted: [note, .init(digest: mine, at: nil), note]), asked: asked) == .request(asked))
        let typed = AgentAcceptedMessage(digest: AgentPromptDigest.of("typed later"), at: nil)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: nil, prompt: nil, accepted: [.init(digest: mine, at: nil), typed, note]), asked: asked) == nil)
        #expect(SpokenResult.cause(after: AgentTurnInput(from: .other, prompt: nil, accepted: [note]), asked: asked) == .sender(.other))
    }

    @Test func aSenderCueJoinsTheConversationNameWithoutAddingASentence() {
        #expect(SpokenResult.line("Done.", name: "auth", cause: .sender(.agent)).text == "auth, answering another agent: Done.")
        #expect(SpokenResult.line("Done.", name: "", cause: .sender(.task)).text == "After a background task: Done.")
        #expect(SpokenResult.line("Done.", name: "auth", cause: .request("Fix it.")).text == "auth: Done.")
        #expect(SpokenResult.line("Done.", name: "auth", cause: nil).text == "auth: Done.")
        for sender in AgentTurnInput.Sender.allCases {
            let cue = SpokenResult.line("Done.", name: "auth", cause: .sender(sender)).text
            #expect(cue.split(separator: " ").count <= 6)
            #expect(cue.filter { ".!?".contains($0) }.count == 1)
        }
    }

    @Test func theConversationAndItsCueAreSpokenApartFromTheReply() {
        #expect(SpokenResult.line("Done.", name: "auth") == SpokenLine(lead: "auth", body: "Done."))
        #expect(SpokenResult.line("Done.", name: "auth", cause: .request("Fix it.")) == SpokenLine(lead: "auth", body: "Done."))
        #expect(SpokenResult.line("Done.", name: "auth", cause: .sender(.agent)) == SpokenLine(lead: "auth, answering another agent", body: "Done."))
        #expect(SpokenResult.line("Done.", name: "", cause: .sender(.task)) == SpokenLine(lead: "After a background task", body: "Done."))
        #expect(SpokenResult.line("Done.", name: "") == SpokenLine(lead: nil, body: "Done."))
        let merged = SpokenResult.unavailable(names: ["api", "docs", "auth"])
        #expect(SpokenResult.line(merged.body, name: merged.name).lead == "api, docs and auth")
    }

    @Test func theSummarizerSeesTheRequestBeforeTheReplyBothRedacted() {
        let tokenizer = Tokenizer()
        let request = SpokenResult.request(
            answer: "Rotated sk-abcdefghijklmnopqrstuvwxyz1234 and the tests pass.", asked: "Rotate the key sk-zyxwvutsrqponmlkjihgfedcba9876 please",
            prompt: "Summarize.", tokenizer: tokenizer)
        #expect(request.user.hasPrefix("Request:\n"))
        #expect(request.user.contains("\n\nReply:\n"))
        #expect(!request.user.contains("sk-abcdef"))
        #expect(!request.user.contains("sk-zyxw"))
        #expect(request.system.contains("⟦SN:"))
        let long = String(repeating: "word ", count: 2_000)
        let bounded = SpokenResult.request(answer: "Done.", asked: long, prompt: "p", tokenizer: Tokenizer())
        #expect(bounded.user.count <= SpokenResult.askedCharacterLimit + 100)
        #expect(SpokenResult.request(answer: "All green.", asked: nil, prompt: "p", tokenizer: Tokenizer()).user == "All green.")
    }

    @Test func aChangedInstructionIsToldWhichPartIsTheRequestOnlyWhenOneIsSent() {
        let custom = SpokenResult.request(answer: "Done.", asked: "Fix it.", prompt: "Be brief.", tokenizer: Tokenizer()).system
        #expect(custom.hasPrefix("Be brief.\n\n"))
        #expect(custom.contains("Summarize the reply"))
        #expect(SpokenResult.request(answer: "Done.", asked: nil, prompt: "Be brief.", tokenizer: Tokenizer()).system == "Be brief.")
        let standard = SpokenResultSettings.defaultPrompt
        #expect(SpokenResult.request(answer: "Done.", asked: "Fix it.", prompt: standard, tokenizer: Tokenizer()).system == standard)
    }

    @Test func theDefaultPromptOpensWithTheTaskTheReplyDoesAndNeverRepeatsTheRequest() {
        let prompt = SpokenResultSettings.defaultPrompt
        #expect(prompt.contains("about 25 words in all"))
        #expect(prompt.contains("under \"Request:\" and the reply does what it asked, open with two to five words naming that task"))
        #expect(prompt.contains("When the request only adds a note"))
        #expect(prompt.contains("Never repeat the request or the agent's acknowledgment of it"))
    }

    @Test func theDefaultPromptLeadsWithAFailureWhereverTheReplyStatesIt() {
        let prompt = SpokenResultSettings.defaultPrompt
        #expect(prompt.contains("comes first, wherever the reply states it, even in a list near the end"))
        #expect(prompt.contains("say plainly that it failed, is unverified, or waits on them"))
    }

    @Test func theDefaultPromptNamesWhatALinkOrIdentifierPointsToInsteadOfReadingIt() {
        let prompt = SpokenResultSettings.defaultPrompt
        #expect(prompt.contains("Never say a link, file name or path, commit hash, ID, issue number, or address, in any form, nor a name with digits in it"))
        #expect(prompt.contains("name only its kind"))
        #expect(prompt.contains("round large numbers"))
        #expect(prompt.contains("Use only what the reply states"))
    }

    @Test func aPlainReplyNeedsNoTokenNoteAndABoundedRequestNeverExceedsTheInputLimit() {
        let tokenizer = Tokenizer()
        let request = SpokenResult.request(answer: "All green.", prompt: "Summarize.", tokenizer: tokenizer)
        #expect(request.system == "Summarize.")
        let huge = String(repeating: "x", count: SpokenResult.inputCharacterLimit * 2)
        #expect(SpokenResult.request(answer: huge, prompt: "p", tokenizer: Tokenizer()).user.count <= SpokenResult.inputCharacterLimit)
    }

    @Test func theDefaultPromptAsksForAFewSpokenSentencesAndIsUsedUntilChanged() {
        var settings = SpokenResultSettings()
        #expect(!settings.isOn)
        #expect(settings.effectivePrompt == SpokenResultSettings.defaultPrompt)
        #expect(SpokenResultSettings.defaultPrompt.contains("sentences"))
        #expect(SpokenResultSettings.defaultPrompt.contains("about 25 words"))
        #expect(SpokenResultSettings.defaultPrompt.contains("Leave out everything else"))
        settings.enabled = true
        settings.connection = "omlx"
        settings.prompt = "Be brief."
        #expect(settings.isOn)
        #expect(settings.effectivePrompt == "Be brief.")
    }
}

struct SpokenResultSettingsDecodeTests {
    @Test func spokenResultSettingsAreReadFromTheirOwnTableAndDefaultWhenAbsent() throws {
        let absent = try SettingsStore.decode(from: "schema_version = 1")
        #expect(absent.agents.spokenResult == SpokenResultSettings())
        let present = try SettingsStore.decode(from: """
        schema_version = 1

        [agents.spoken_result]
        connection = "omlx"
        prompt = "Two sentences."
        voice = "com.apple.voice.compact.en-US.Samantha"
        """)
        #expect(present.agents.spokenResult == SpokenResultSettings(connection: "omlx", prompt: "Two sentences.", voice: "com.apple.voice.compact.en-US.Samantha"))
    }
}

struct SpokenResultEnablementTests {
    @Test func textOnlyIsSavedBesideTheChosenVoice() throws {
        var settings = Settings.defaults
        settings.agents.spokenResult = SpokenResultSettings(enabled: true, voice: "bf_emma", textOnly: true)
        let reread = try SettingsStore.decode(from: SettingsStore.encode(settings)).agents.spokenResult
        #expect(reread.textOnly && reread.voice == "bf_emma" && reread.enabled)
    }

    @Test func theStillWorkingCueIsOffUntilTurnedOnAndIsSaved() throws {
        #expect(!SpokenResultSettings().stillWorking)
        var settings = Settings.defaults
        settings.agents.spokenResult = SpokenResultSettings(enabled: true, stillWorking: true)
        #expect(try SettingsStore.decode(from: SettingsStore.encode(settings)).agents.spokenResult.stillWorking)
        #expect(try SettingsStore.encode(settings).contains("still_working = true"))
    }

    @Test func readingAloudIsItsOwnSwitchAndNeedsAServiceToSpeak() {
        let off = SpokenResultSettings(enabled: false, connection: "omlx", prompt: "Be brief.", voice: "bf_emma")
        #expect(!off.isOn)
        #expect(off.connection == "omlx" && off.prompt == "Be brief." && off.voice == "bf_emma")
        let noService = SpokenResultSettings(enabled: true)
        #expect(noService.enabled && !noService.isOn)
        #expect(SpokenResultSettings(enabled: true, connection: "omlx").isOn)
    }

    @Test func updatesStayOffUntilTurnedOnEvenWithAServiceSaved() throws {
        let saved = try SettingsStore.decode(from: """
        schema_version = 1

        [agents.spoken_result]
        connection = "omlx"
        """)
        #expect(!saved.agents.spokenResult.enabled)
        #expect(!SpokenResultSettings(connection: "omlx").enabled)
    }

    @Test func aResultStartsWithItsConversationAndAFailedSummarySaysSo() {
        #expect(SpokenResult.line("Done.", name: "keyscribe blue").text == "keyscribe blue: Done.")
        #expect(SpokenResult.line("Done.", name: "").text == "Done.")
    }

    @Test func aConversationNeedingAttentionIsSpokenInTheSessionListsOwnWords() {
        #expect(SpokenResult.notice(.approval) == "Waiting for approval.")
        #expect(SpokenResult.notice(.question) == "Waiting for an answer.")
        #expect(SpokenResult.notice(.disconnected) == "Disconnected before it finished.")
        #expect(SpokenResult.notice(.waiting(AgentPrompt(title: "Allow?"))) == "Waiting for you.")
    }

    @Test func aPromptOfAKnownKindIsSpokenAsWhatItWaitsFor() {
        #expect(SpokenResult.notice(.waiting(AgentPrompt(kind: "confirm", detail: "git push"))) == "Waiting for approval.")
        for kind in ["select", "input", "editor"] {
            #expect(SpokenResult.notice(.waiting(AgentPrompt(kind: kind, title: "Which branch?"))) == "Waiting for an answer.")
        }
        #expect(SpokenResult.notice(.waiting(AgentPrompt(kind: "custom", title: "Sign in"))) == "Waiting for you.")
    }

    @Test func unavailableSummariesWaitingTogetherAreNamedInOneNotice() {
        func notice(_ names: [String]) -> String {
            let merged = SpokenResult.unavailable(names: names)
            return SpokenResult.line(merged.body, name: merged.name).text
        }
        #expect(notice(["keyscribe blue"]) == "keyscribe blue: No summary of the long reply. Open the conversation for the result.")
        #expect(notice([""]) == "No summary of the long reply. Open the conversation for the result.")
        #expect(notice(["api", "docs"]) == "api and docs: No summaries of the long replies. Open the conversations for the results.")
        #expect(notice(["api", "docs", "web"]) == "api, docs and web: No summaries of the long replies. Open the conversations for the results.")
        #expect(notice(["", ""]) == "No summaries of the long replies. Open the conversations for the results.")
        #expect(notice(["api", ""]) == "api: No summary of the long reply. Open the conversation for the result.")
        #expect(notice(["api", "docs", "api"]) == "api and docs: No summaries of the long replies. Open the conversations for the results.")
        #expect(notice(["api", "api"]) == "api: No summary of the long reply. Open the conversation for the result.")
    }
}

struct SpokenSummaryLengthTests {
    private func words(_ count: Int, _ word: String = "word") -> String {
        Array(repeating: word, count: count).joined(separator: " ")
    }

    @Test func aSummaryOfAnyReasonableLengthIsReadAsTheModelWroteIt() {
        let summary = words(SpokenResult.runawayWordLimit)
        #expect(SpokenResult.held(summary) == .init(text: summary, shortened: false))
        #expect(SpokenResult.held("The suite passed.") == .init(text: "The suite passed.", shortened: false))
    }

    @Test func aRunawaySummaryIsCutAtTheLastSentenceThatFits() {
        let opening = "The suite passed. " + words(SpokenResult.runawayWordLimit - 6) + " and one more."
        let runaway = opening + " " + words(40, "extra")
        let held = SpokenResult.held(runaway)
        #expect(held.shortened)
        #expect(held.text == opening)
        #expect(held.text.split(separator: " ").count <= SpokenResult.runawayWordLimit)
    }

    @Test func aRunawaySummaryWithNoSentenceEndIsCutAtTheLimitAndMarked() {
        let held = SpokenResult.held(words(SpokenResult.runawayWordLimit + 50))
        #expect(held.shortened)
        #expect(held.text == words(SpokenResult.runawayWordLimit) + "…")
    }

    @Test func aRunawaySummaryWhoseOnlySentenceEndIsVeryEarlyKeepsTheWordsThatFit() {
        let held = SpokenResult.held("Done. " + words(SpokenResult.runawayWordLimit + 50))
        #expect(held.shortened)
        #expect(held.text == "Done. " + words(SpokenResult.runawayWordLimit - 1) + "…")
    }
}

struct AgentHostSettingsTests {
    @Test func noHostIsOnUntilTheUserTurnsItOn() throws {
        #expect(try SettingsStore.decode(from: "schema_version = 1").agents.hosts == [])
        let saved = try SettingsStore.decode(from: """
        schema_version = 1

        [agents]
        hosts = ["bb", "other"]
        """)
        #expect(saved.agents.hosts == ["bb", "other"])
    }

    @Test func turnedOnHostsSurviveARoundTrip() throws {
        var settings = Settings.defaults
        settings.agents.hosts = ["bb"]
        #expect(try SettingsStore.decode(from: SettingsStore.encode(settings)).agents.hosts == ["bb"])
    }
}
