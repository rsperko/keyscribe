import Foundation
import KeyScribeKit
import Testing

struct RoamAnswersTests {
    static let root = "01a2c710-e889-7363-b5fc-f246837313db"
    static let chat = "01a2c710-f61a-7363-b5fc-f3297a0b3263"

    @Test(arguments: [
        ("/w/\(root)/\(chat)?app=pi.coding.app", chat), ("/at/w/\(chat)", chat), ("/w/\(root)/\(chat)/t/01a2c710-aaaa-7363-b5fc-f3297a0b3263", chat),
        ("/w/\(root)", root), ("/?app=pi.home.app", nil), ("/w/", nil), ("/w/notes", nil),
    ] as [(String, String?)])
    func theAddressNamesTheConversationItsPathEndsIn(path: String, place: String?) throws {
        #expect(RoamAnswers.place(in: try #require(URL(string: "http://127.0.0.1:8123\(path)"))) == place)
    }

    @Test(arguments: [
        (nil, "http://127.0.0.1:8123/at/w/\(chat)"),
        ("http://localhost:8123/w/\(root)/\(chat)/t/x?app=pi.coding.app#end", "http://localhost:8123/at/w/\(chat)"),
    ] as [(String?, String)])
    func aConversationsPageOpensAtTheAddressPiRoamWasLastSeenAt(seen: String?, page: String) {
        #expect(RoamAnswers.page(port: 8123, chat: Self.chat, seen: seen.flatMap(URL.init(string:)))?.absoluteString == page)
    }

    @Test func theAnswersToOpenAndRenameAreReadOrCountAsNone() {
        #expect(RoamAnswers.shown(Data(#"{"result":{"shown":true}}"#.utf8)) == true)
        #expect(RoamAnswers.shown(Data(#"{"result":{"shown":false}}"#.utf8)) == false)
        #expect(RoamAnswers.shown(Data("no".utf8)) == nil)
        #expect(RoamAnswers.renamed(Data(#"{"result":{"renamed":true}}"#.utf8)))
        #expect(!RoamAnswers.renamed(Data(#"{"result":{"shown":true}}"#.utf8)))
    }

    @Test func theListKeepsSidebarNamesAndTheProjectThatTellsThemApart() {
        let answer = Data(#"{"result":[{"id":"\#(Self.chat)","title":"@ultimate","place":"kestrel","activeAt":7},{"id":"\#(Self.root)","title":"Notes","place":""}]}"#.utf8)
        let rows = RoamAnswers.listed(answer)
        #expect(rows?.map(\.handle) == ["@ultimate", "Notes"])
        #expect(rows?.map(\.workspace) == ["kestrel", nil])
        #expect(rows?.first?.activeAt == 7)
        #expect(RoamAnswers.listed(Data("{}".utf8)) == nil)
    }

    @Test(arguments: [("loaded", RoamAnswers.Plugin.loaded), ("off", .off), ("changed", .waiting), ("refused", .waiting)])
    func thePluginsStateIsReadByName(state: String, expected: RoamAnswers.Plugin) {
        let answer = Data(#"{"v":1,"plugins":[{"name":"pi.home","state":"loaded"},{"name":"keyscribe.dictation","state":"\#(state)"}]}"#.utf8)
        #expect(RoamAnswers.plugin("keyscribe.dictation", listed: answer) == expected)
        #expect(RoamAnswers.plugin("other.dictation", listed: answer) == .absent)
        #expect(RoamAnswers.plugin("keyscribe.dictation", listed: Data("no".utf8)) == nil)
    }

    @Test func onlyRunningPisAreNamed() {
        let answer = Data(#"{"v":1,"pis":[{"name":"default","state":"running"},{"name":"work","state":"stopped"}]}"#.utf8)
        #expect(RoamAnswers.running(answer) == ["default"])
        #expect(RoamAnswers.running(Data(#"{"v":1,"pis":[]}"#.utf8)) == [])
        #expect(RoamAnswers.running(Data()) == nil)
    }

    @Test func aFailedBuildIsSaidInPiRoamsWords() {
        let output = "server  server  reloaded\nworkers  failed to build (no host ran it): keyscribe.dictation\n    plugin \"keyscribe\": its worker facet failed to build:\n    worker.ts:1:6: Expected \";\"\nweb  reloaded"
        #expect(RoamAnswers.buildProblem(output)?.hasPrefix("workers  failed to build") == true)
        #expect(RoamAnswers.buildProblem("server  server  reloaded") == nil)
    }
}
