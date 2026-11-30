import Foundation
import Testing
@testable import KeyScribeKit

struct CheatSheetPhraseTests {
    private static let sheet = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/cheat_sheet.md")
    static let alternativesPage = "Other ways to say it"

    private static let fills = [
        "[name]": "backend", "[instruction]": "run the tests", "[question]": "what changed", "[message]": "lunch is at noon",
        "[words]": "scratch that", "[app]": "Mail", "[app or window]": "Notes", "[saved place]": "reading list",
        "[saved action]": "new note", "[input]": "buy milk", "[tab search]": "browser", "[title or site]": "inbox", "[item]": "inbox",
    ]

    enum Effect {
        case edit(String)
        case help
        case mode(String)
        case voice(VoiceCommandResolution)
        case answer(VoiceCommandChoiceAnswer)
        case address(AgentAddress)
        case status(AgentStatusQuery)
        case rename(String)
        case intent(VoiceCommandIntent)
        case hostCommand(String)
    }

    private static let mail = VoiceCommandCatalog.App(name: "Mail", bundleId: "com.apple.mail")
    private static let notes = VoiceCommandCatalog.App(name: "Notes", bundleId: "com.apple.Notes")
    private static let slack = VoiceCommandCatalog.App(name: "Slack", bundleId: "com.tinyspeck.slackmacgap")
    private static let mailInbox = VoiceCommandCatalog.SidebarItem(bundleId: mail.bundleId, pid: 1, name: "Inbox", section: nil, path: [0])
    private static let slackGeneral = VoiceCommandCatalog.SidebarItem(bundleId: slack.bundleId, pid: 2, name: "general", section: nil, path: [0])
    private static let readingList = VoiceCommandPlace(name: "Reading list", target: .url("https://example.com/list"))
    private static let browser = VoiceCommandPlace(name: "Browser", target: .tabSearch)
    private static let newNote = VoiceCommandScript(name: "New note", run: ["/bin/note", "{text}"])
    private static let inbox = VoiceCommandCatalog.Tab(
        browserBundleId: "com.apple.Safari", window: 1, tab: 1, url: "https://mail.example.com/", title: "Inbox")

    private static let toBackend = AgentAddress.name("backend", body: "run the tests")

    private static let expected: [String: [String: Effect]] = [
        "Dictate & fix": [
            "insert new line": .edit("alpha beta\ngamma delta"),
            "insert a new line": .edit("alpha beta\ngamma delta"),
            "insert newline": .edit("alpha beta\ngamma delta"),
            "insert new paragraph": .edit("alpha beta\n\ngamma delta"),
            "insert a new paragraph": .edit("alpha beta\n\ngamma delta"),
            "insert tab character": .edit("alpha beta\tgamma delta"),
            "insert a tab character": .edit("alpha beta\tgamma delta"),
            "scratch that": .edit("gamma delta"),
            "insert clipboard contents": .edit("alpha beta COPIED gamma delta"),
            "insert the clipboard contents": .edit("alpha beta COPIED gamma delta"),
            "insert clipboard as code": .edit("alpha beta\n```\nCOPIED\n```\ngamma delta"),
            "insert clipboard as a code block": .edit("alpha beta\n```\nCOPIED\n```\ngamma delta"),
            "begin verbatim scratch that end verbatim": .edit("alpha beta scratch that gamma delta"),
            "what can I say?": .help,
            "show commands": .help,
        ],
        "Format & choose a mode": [
            "lunch is at noon as an email": .mode("email"),
            "run the tests as a prompt": .mode("ai-prompt"),
            "as prompt": .mode("ai-prompt"),
        ],
        "Move around & run commands": [
            "open Mail": .voice(.action(.app(mail))),
            "launch Mail": .voice(.action(.app(mail))),
            "please open Mail": .voice(.action(.app(mail))),
            "open Mail, please": .voice(.action(.app(mail))),
            "switch to Notes": .voice(.action(.app(notes))),
            "go to Notes": .voice(.action(.app(notes))),
            "focus Notes": .voice(.action(.app(notes))),
            "focus on Notes": .voice(.action(.app(notes))),
            "open reading list": .voice(.action(.place(readingList, .openURL("https://example.com/list", browser: nil)))),
            "run new note buy milk": .voice(.action(.script(newNote, arguments: ["buy milk"]))),
            "open browser inbox": .voice(.action(.tab(inbox))),
            "open Mail inbox": .voice(.action(.sidebarItem(mailInbox))),
            "open Slack general": .voice(.action(.sidebarItem(slackGeneral))),
            "go back": .voice(.action(.goBack)),
            "repeat that": .voice(.action(.repeatSummary)),
            "read the whole reply": .voice(.action(.readReply)),
            "say that again": .voice(.action(.repeatSummary)),
            "that sounded wrong": .voice(.action(.keepReply)),
            "cancel": .voice(.cancelled),
            "never mind": .voice(.cancelled),
            "what can I say?": .help,
            "two": .answer(.select(1)),
            "number two": .answer(.select(1)),
            "second": .answer(.select(1)),
            "the second one": .answer(.select(1)),
            "the last one": .answer(.select(1)),
        ],
        "Talk to agents": [
            "run the tests": .address(.none(body: "run the tests")),
            "tell backend run the tests": .address(toBackend),
            "backend, run the tests": .address(toBackend),
            "ask backend what changed": .address(.name("backend", body: "what changed")),
            "open backend": .address(.open(.name("backend", body: ""))),
            "switch to backend": .address(.open(.name("backend", body: ""))),
            "go to backend": .address(.open(.name("backend", body: ""))),
            "tell conversation two run the tests": .address(.row(2, body: "run the tests")),
            "open conversation two": .address(.open(.row(2, body: ""))),
            "open session two": .address(.open(.row(2, body: ""))),
            "check on backend": .status(.check(.name("backend", body: ""))),
            "check on conversation two": .status(.check(.row(2, body: ""))),
            "check on this conversation": .status(.check(nil)),
            "check on all conversations": .status(.all),
            "who needs me?": .status(.all),
            "rename this conversation to backend": .rename("backend"),
            "rename this session to backend": .rename("backend"),
            "name this conversation backend": .rename("backend"),
            "call this conversation backend": .rename("backend"),
            "rename conversation to backend": .rename("backend"),
            "slash compact": .hostCommand("compact"),
            "repeat that": .intent(.repeatSummary),
            "read the whole reply": .intent(.readReply),
            "that sounded wrong": .intent(.keepReply),
            "go back": .intent(.goBack),
            "cancel": .intent(.cancel),
            "never mind": .intent(.cancel),
            "what can I say?": .help,
        ],
    ]

    struct Phrase: CustomStringConvertible {
        let section: String
        let said: String
        let isAlternative: Bool
        var description: String { "\(section): \(said)" }
    }

    static let pageFills = ["Dictate & fix": "scratch that", "Move around & run commands": "inbox", "Talk to agents": "run the tests"]

    static func phrases() throws -> [Phrase] {
        var page = ""
        var heading = ""
        var phrases: [Phrase] = []
        for line in try String(contentsOf: sheet, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { page = String(line.dropFirst(3)) }
            if line.hasPrefix("### ") { heading = String(line.dropFirst(4)) }
            let section = page == alternativesPage ? heading : page
            guard line.hasPrefix("| `") else { continue }
            let say = line.split(separator: "|", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            for span in say.components(separatedBy: "`").enumerated() where span.offset % 2 == 1 {
                var said = span.element
                for (placeholder, value) in fills { said = said.replacingOccurrences(of: placeholder, with: value) }
                guard !said.contains("[") else { continue }
                phrases.append(Phrase(section: section, said: said, isAlternative: page == alternativesPage))
            }
        }
        return phrases
    }

    @Test func theSheetHasPhrasesInEverySection() throws {
        let sections = Set(try Self.phrases().map(\.section))
        for expected in Self.expected.keys { #expect(sections.contains(expected)) }
    }

    @Test(arguments: try phrases())
    func everyPhraseOnTheSheetDoesWhatItsRowSays(_ phrase: Phrase) throws {
        let effect = try #require(Self.expected[phrase.section]?[phrase.said], "no expected effect for \(phrase); add one here")
        switch effect {
        case .help: #expect(VoiceCommandGrammar.parse(phrase.said) == .help)
        case .edit(let output): #expect(Self.edited(phrase.said) == output)
        case .mode(let id): #expect(Self.routed(phrase.said) == id)
        case .voice(let resolution): #expect(VoiceCommandResolver.resolve(phrase.said, catalog: Self.catalog) == resolution)
        case .answer(let answer): #expect(VoiceCommandChoiceAnswer.parse(phrase.said, count: 2) == answer)
        case .address(let address): #expect(AgentAddress.parse(phrase.said, names: ["backend"]) == address)
        case .status(let query): #expect(AgentStatusQuery.parse(phrase.said, names: ["backend"]) == query)
        case .rename(let name): #expect(AgentRename.parse(phrase.said) == .rename(name))
        case .intent(let intent): #expect(VoiceCommandGrammar.parse(phrase.said) == intent)
        case .hostCommand(let id):
            let command = AgentHostCommand(id: id, title: id, words: [id], native: "/" + id)
            #expect(AgentCommandSpeech.match(Self.take(phrase.said), in: [command]) == .run(command, argument: nil))
        }
    }

    static func take(_ said: String) -> TakeText {
        TakeText(said, pipeline: Pipeline([]), trimsTrailingPunctuation: false)
    }

    static func kind(of said: String, on page: String) -> String? {
        if VoiceCommandGrammar.parse(said) == .help { return "help" }
        switch page {
        case "Dictate & fix":
            return "edit:\(edited(said))"
        case "Move around & run commands":
            let intent = VoiceCommandGrammar.parse(said)
            if intent == nil, case .select = VoiceCommandChoiceAnswer.parse(said, count: 2) { return "answer" }
            let reach = if case .focus(_, let reach) = intent { "\(reach)" } else { "" }
            switch VoiceCommandResolver.resolve(said, catalog: catalog) {
            case .action(let action): return "voice:\(reach):\(caseName(action))"
            case .cancelled: return "voice:cancel"
            case let other: return "unresolved:\(caseName(other))"
            }
        case "Talk to agents":
            if case .rename = AgentRename.parse(said) { return "rename" }
            if AgentCommandSpeech.isCommandForm(take(said)) { return "hostCommand" }
            if let query = AgentStatusQuery.parse(said, names: ["backend"]) {
                if case .check(let address?) = query { return "status:check:\(caseName(address))" }
                return "status:\(String(describing: query))"
            }
            if let intent = VoiceCommandGrammar.parse(said), [.repeatSummary, .readReply, .keepReply, .cancel, .goBack].contains(intent) {
                return "intent:\(intent)"
            }
            let address = AgentAddress.parse(said, names: ["backend"])
            let asks = said.lowercased().hasPrefix("ask ") ? ":ask" : ""
            if case .open(let inner) = address { return "address:open:\(caseName(inner))" }
            return "address:\(caseName(address))\(asks)"
        default:
            return nil
        }
    }

    private static func caseName(_ value: Any) -> String {
        String(String(describing: value).prefix { $0 != "(" })
    }

    private static var catalog: VoiceCommandCatalog {
        var catalog = VoiceCommandCatalog(
            places: [readingList, browser], scripts: [newNote], runningApps: [mail, notes, slack], installedApps: [mail, notes, slack],
            tabs: [inbox], windows: .complete([]))
        catalog.findsInApps = true
        catalog.sidebarItems = [mailInbox, slackGeneral]
        catalog.tabBrowsers = [inbox.browserBundleId]
        return catalog
    }

    private static var pipeline: Pipeline {
        TakeStages.dictation(
            text: TakeStages.text(liveEdits: true, rules: [], numbers: false, dictionary: []),
            clip: { ClipboardTokenizer.Clip(text: "COPIED") }, redaction: false)
    }

    private static func edited(_ said: String) -> String {
        let pipeline = pipeline
        let payload = pipeline.forward("alpha beta, \(said), gamma delta")
        return pipeline.restore(payload.text)
    }

    private static func routed(_ said: String) -> String? {
        let text = said.hasPrefix("as ") ? "lunch is at noon \(said)" : said
        let modes = ModeStore.starterModes().map { mode -> Mode in
            var mode = mode
            mode.enabled = true
            return mode
        }
        return ModeResolver.resolvePhaseB(eligibleModes: modes, transcript: text).routedModeId
    }
}
