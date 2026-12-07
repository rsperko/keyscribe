import Testing
@testable import KeyScribeKit

struct VoiceCommandGrammarTests {
    @Test func aModeThatAnswersQuestionsTakesWhatCanISayAsAQuestionButStillShowsCommands() {
        #expect(VoiceCommandGrammar.asksForHelp("What can I say?", answersQuestions: false))
        #expect(VoiceCommandGrammar.asksForHelp("show commands", answersQuestions: false))
        #expect(!VoiceCommandGrammar.asksForHelp("What can I say?", answersQuestions: true))
        #expect(!VoiceCommandGrammar.asksForHelp("please, what can I say", answersQuestions: true))
        #expect(VoiceCommandGrammar.asksForHelp("Show commands.", answersQuestions: true))
        #expect(!VoiceCommandGrammar.asksForHelp("what can I say about this", answersQuestions: false))
    }

    @Test(arguments: [
        ("switch to ghostty", "ghostty", VoiceCommandReach.running),
        ("Switch to Chrome.", "chrome", .running),
        ("go to gmail", "gmail", .running),
        ("focus vscode", "vscode", .running),
        ("focus on the terminal", "terminal", .running),
        ("open VS Code", "vs code", .opening),
        ("Launch Safari!", "safari", .opening),
        ("  switch   to   the   browser  ", "browser", .running),
        ("Switch to, Slack.", "slack", .running),
        ("switch to Mail?", "mail", .running),
        ("Open the Slack general", "slack general", .opening),
    ])
    func parsesANavigationCommand(transcript: String, target: String, reach: VoiceCommandReach) {
        #expect(VoiceCommandGrammar.parse(transcript) == .focus(target: target, reach: reach))
    }

    @Test(arguments: [
        "switch two", "switch too", "which to", "which two", "which too",
        "witch to", "witch two", "witch too", "go two", "go too",
    ])
    func acceptsSoundAlikesOnlyAsCommandPrefixes(_ prefix: String) {
        #expect(VoiceCommandGrammar.parse("\(prefix) the Mail.") == .focus(target: "mail", reach: .running))
        #expect(VoiceCommandGrammar.parse(prefix) == nil)
        #expect(VoiceCommandGrammar.parse("\(prefix) the") == nil)
        #expect(VoiceCommandGrammar.parse("please \(prefix) Mail") == nil)
    }

    @Test func preservesSoundAlikesInsideTheTarget() {
        #expect(VoiceCommandGrammar.parse("Which too Which to Choose") == .focus(target: "which to choose", reach: .running))
        #expect(VoiceCommandGrammar.parse("open Witch Too") == .focus(target: "witch too", reach: .opening))
    }

    @Test(arguments: ["go back", "Go back.", "GO BACK!", "  go   back "])
    func parsesGoBack(transcript: String) {
        #expect(VoiceCommandGrammar.parse(transcript) == .goBack)
    }

    @Test(arguments: ["repeat that", "Repeat that.", "say that again", "Say that again!"])
    func parsesRepeatThat(transcript: String) {
        #expect(VoiceCommandGrammar.parse(transcript) == .repeatSummary)
    }

    @Test(arguments: ["read the whole reply", "Read the whole reply.", "read the full reply", "please read the whole reply"])
    func parsesReadTheWholeReply(transcript: String) {
        #expect(VoiceCommandGrammar.parse(transcript) == .readReply)
    }

    @Test func readTheWholeReplyInsideALongerTakeIsText() {
        #expect(VoiceCommandGrammar.parse("read the whole reply and fix the typos") == nil)
    }

    @Test(arguments: ["that sounded wrong", "That sounded wrong.", "that sounded garbled", "that sounded wrong please"])
    func parsesThatSoundedWrong(transcript: String) {
        #expect(VoiceCommandGrammar.parse(transcript) == .keepReply)
    }

    @Test(arguments: [("run Foo", "foo"), ("Run deploy Staging-2!", "deploy staging 2")])
    func parsesAScriptCommand(transcript: String, target: String) {
        #expect(VoiceCommandGrammar.parse(transcript) == .runScript(target: target))
    }

    @Test(arguments: [
        "",
        "   ",
        "switch to",
        "Go to.",
        "open the",
        "I want to switch to chrome",
        "go back to slack",
        "hello world",
        "switchboard",
        "opening",
        "run",
        "running foo",
        "which Mail",
        "witch Mail",
        "which together Mail",
        "witch toolbox",
        "go toolbox",
        "lunch Safari",
        "ran deploy",
        "Ron deploy",
        "rune deploy",
        "go bag",
        "repeat that test",
        "repeat",
        "say that",
    ])
    func rejectsAnythingElse(transcript: String) {
        #expect(VoiceCommandGrammar.parse(transcript) == nil)
    }

    @Test func keyFoldsCaseDiacriticsAndPunctuation() {
        #expect(VoiceCommandText.key("Café — Notes.") == "cafe notes")
        #expect(VoiceCommandText.key("VS-Code") == "vs code")
        #expect(VoiceCommandText.compact("VS Code") == "vscode")
    }

    @Test func aPlainASCIIKeyIsTheFoldedKey() {
        var generator = SystemRandomNumberGenerator()
        let samples = (0..<2000).map { _ in
            String((0..<Int.random(in: 0...12, using: &generator)).map { _ in Character(UnicodeScalar(UInt8.random(in: 0...127, using: &generator))) })
        } + ["", " ", "  a  b  ", "-x-", "A1 b2", "\t\nTab\u{7F}"]
        for text in samples {
            #expect(VoiceCommandText.key(text) == VoiceCommandText.foldedKey(text), "\(text.debugDescription)")
        }
    }

    @Test(arguments: VoiceCommandPhrase.allCases)
    func everyTaughtPhraseIsOneTheGrammarAccepts(_ phrase: VoiceCommandPhrase) {
        for words in phrase.words {
            let intent = VoiceCommandGrammar.parse(phrase == .goBack ? words : "\(words) mail")
            switch phrase {
            case .open: #expect(intent == .focus(target: "mail", reach: .opening))
            case .switchTo: #expect(intent == .focus(target: "mail", reach: .running))
            case .run: #expect(intent == .runScript(target: "mail"))
            case .goBack: #expect(intent == .goBack)
            }
        }
    }

    @Test func theGuidanceTeachesEveryPhrase() {
        #expect(VoiceCommandPhrase.guidance
                == "say \u{201C}open\u{201D} an app or place, \u{201C}switch to\u{201D} one that\u{2019}s already open, \u{201C}run\u{201D} a script or shortcut, or \u{201C}go back\u{201D}")
    }
}
