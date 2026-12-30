import Foundation
import KeyScribeKit
import Synchronization
import Testing
@testable import KeyScribeApp

@MainActor
struct RoamHostTests {
    nonisolated static let home = "/data/pi"
    nonisolated static let garden = "01a2c70f-2859-7417-a1aa-1811ddc22973"
    nonisolated static let kitchen = "01a2c70f-3820-7417-a1aa-18e6cf277ee9"
    nonisolated static let root = "01a2c710-e889-7363-b5fc-f246837313db"
    static let browser = AgentHostApp(bundle: "com.apple.Safari", pid: 40, name: "Safari", window: "cg:400")

    nonisolated final class Web: Sendable {
        let page = Mutex("http://127.0.0.1:8123/w/\(RoamHostTests.root)/\(RoamHostTests.garden)?app=pi.coding.app")
        let front = Mutex(#"{"result":{"read":true,"focused":true,"conversation":"\#(RoamHostTests.garden)","pageConversation":"\#(RoamHostTests.garden)","seq":4}}"#)
        let answers = Mutex(true)
        let shown = Mutex(true)
        let follows = Mutex(true)
        let window = Mutex("cg:400")
        let asked = Mutex<[String]>([])
        let raised = Mutex<[String]>([])
        let pages = Mutex<[String]>([])
    }

    private func host(_ web: Web = Web(), admits: @escaping @MainActor (String?) -> Bool = { $0 == "inst" }) -> RoamHost {
        RoamHost(
            token: { "secret" }, enrolled: { [NSTemporaryDirectory()] }, admits: admits,
            ask: { port, body, _ in
                guard port == 8123, web.answers.withLock({ $0 }) else { return nil }
                let session = body["session"] as? String ?? ""
                switch body["op"] as? String {
                case "read": return Data(web.front.withLock { $0 }.utf8)
                case "show":
                    web.asked.withLock { $0.append("show \(session)") }
                    let shown = web.shown.withLock { $0 }
                    if shown, web.follows.withLock({ $0 }) { web.page.withLock { $0 = "http://127.0.0.1:8123/w/\(Self.root)/\(session)" } }
                    return Data(#"{"result":{"shown":\#(shown)}}"#.utf8)
                case "rename":
                    web.asked.withLock { $0.append("rename \(session) \(body["name"] as? String ?? "")") }
                    return Data(#"{"result":{"renamed":true}}"#.utf8)
                default: break
                }
                return Data(#"{"result":[{"id":"\#(Self.garden)","title":"Garden plan","place":"kestrel","activeAt":7},{"id":"\#(Self.kitchen)","title":"Kitchen list","place":""}]}"#.utf8)
            },
            frontApp: { AgentHostApp(bundle: "com.apple.Safari", pid: 40, name: "Safari", window: web.window.withLock { $0 }) },
            documentURL: { _ in URL(string: web.page.withLock { $0 }) },
            activate: { app, _ in web.raised.withLock { $0.append(app.window ?? "") }; return true },
            openPage: { page in web.pages.withLock { $0.append(page.absoluteString) }; return true })
    }

    private func hello(_ chat: String = garden, port: Int? = 8123, pid: Int = Int(getpid())) -> AgentEvent {
        .hello(.init(protocolVersion: 3, agent: "pi-roam", agentVersion: "", instance: "i/\(chat)", session: "\(chat)@\(Self.home)", pid: pid, installation: "inst", port: port))
    }

    private func location(_ chat: String) -> AgentHostLocation { AgentHostLocation(host: "pi-roam", instance: Self.home, native: chat) }

    @Test func aPisConversationsAreListedOnceItSaysHelloWithItsPort() async throws {
        let host = host()
        guard case .found(let before, _, _, _, _, _) = await host.scan() else { Issue.record("unreadable"); return }
        #expect(before.isEmpty)
        host.observe(hello(port: nil))
        host.observe(hello())
        guard case .found(let sessions, let titles, _, _, let problem, let workspaces) = await host.scan() else { Issue.record("unreadable"); return }
        #expect(sessions.map(\.host) == [location(Self.garden), location(Self.kitchen)])
        #expect(sessions.allSatisfy { $0.explicitName == nil && $0.alias == nil })
        #expect(titles[location(Self.kitchen).conversationKey] == "Kitchen list")
        #expect(workspaces == [location(Self.garden).conversationKey: "kestrel"])
        #expect(problem == nil)
    }

    @Test func aPiThatStoppedIsNoLongerListedAndOneThatIsSilentKeepsItsList() async throws {
        let web = Web()
        let host = host(web)
        host.observe(hello())
        _ = await host.scan()
        web.answers.withLock { $0 = false }
        guard case .found(let kept, _, _, let carried, let problem, _) = await host.scan() else { Issue.record("unreadable"); return }
        #expect(kept.count == 2)
        #expect(carried.count == 2)
        #expect(problem == "Pi Roam didn\u{2019}t list its conversations. Try again in a moment.")
        host.observe(hello(pid: 99_999_999))
        guard case .found(let gone, _, _, _, _, _) = await host.scan() else { Issue.record("unreadable"); return }
        #expect(gone.isEmpty)
    }

    @Test func aPiWhosePluginWasUninstalledIsNoLongerListed() async throws {
        var connected = true
        let host = host(admits: { _ in connected })
        host.observe(hello())
        guard case .found(let before, _, _, _, _, _) = await host.scan() else { Issue.record("unreadable"); return }
        #expect(before.count == 2)
        connected = false
        guard case .found(let after, _, _, _, let problem, _) = await host.scan() else { Issue.record("unreadable"); return }
        #expect(after.isEmpty)
        #expect(problem == nil)
    }

    @Test(arguments: ["http://127.0.0.1:8123/", "http://localhost:8123/", "http://[::1]:8123/"])
    func aPageOnThisMacIsRecognisedHoweverItsAddressIsWritten(page: String) throws {
        #expect(PageHost.isOnThisMac(try #require(URL(string: page))))
    }

    @Test func onlyThePluginClosesAQuestionHereWhileTheOlderUltimatesEndsWithItsTurn() {
        #expect(!host().listsStates)
        #expect(UltimateHost().listsStates)
    }

    @Test func thePageInFrontNamesTheConversationItsMessageBoxBelongsTo() async throws {
        let host = host()
        host.observe(hello())
        _ = await host.scan()
        let focus = try #require(await host.freshFocusInFront())
        #expect(focus.conversation == location(Self.garden))
        #expect(focus.fresh)
        #expect(focus.problem == nil)
    }

    @Test func aPageThatHoldsTheDictationSaysWhy() async throws {
        let web = Web()
        web.front.withLock { $0 = #"{"result":{"read":true,"focused":true,"conversation":null,"pageConversation":"\#(Self.garden)","problem":"A dialog covers it."}}"# }
        let host = host(web)
        host.observe(hello())
        _ = await host.scan()
        let focus = try #require(await host.freshFocusInFront())
        #expect(focus.conversation == nil)
        #expect(focus.problem == "A dialog covers it.")
    }

    @Test(arguments: ["http://127.0.0.1:4747/?conversation=61", "https://example.com/w/\(root)/\(garden)", "http://ultimate.localhost:4747/?conversation=61"])
    func anotherAppsPageIsNotPiRoams(page: String) async {
        let web = Web()
        web.page.withLock { $0 = page }
        let host = host(web)
        host.observe(hello())
        _ = await host.scan()
        #expect(await host.freshFocusInFront() == nil)
    }

    @Test func withBothConnectedEachClaimsOnlyItsOwnPage() async throws {
        let web = Web()
        let roam = host(web)
        roam.observe(hello())
        _ = await roam.scan()
        let ultimate = UltimateHost(
            home: "/u", enrolled: { [NSTemporaryDirectory()] },
            readProjects: { _ in [.init(home: "/u/.ultimate/projects/app", project: .init(root: "/w/app", name: "app"), lock: .init(pid: 9, port: 4747))] },
            readConversations: { _, _ in .connector([.init(id: "61", folder: "/w/app")]) }, readFront: { _, _ in .declined },
            frontApp: { Self.browser }, documentURL: { _ in URL(string: web.page.withLock { $0 }) })
        _ = await ultimate.scan()
        #expect(await ultimate.freshFocusInFront() == nil)
        #expect(await roam.freshFocusInFront()?.copy?.name == "Pi Roam")
        web.page.withLock { $0 = "http://ultimate.localhost:4747/?conversation=61" }
        #expect(await ultimate.freshFocusInFront()?.copy?.name == "Ultimate for app")
        #expect(await roam.freshFocusInFront() == nil)
    }

    private func opened(_ web: Web, claiming chat: String? = garden) async -> RoamHost {
        let host = host(web)
        host.observe(hello())
        _ = await host.scan()
        if let chat { await claim(chat, host) }
        web.asked.withLock { $0 = [] }
        return host
    }

    private func claim(_ chat: String, _ host: RoamHost) async {
        host.observe(.shown(
            session: "\(chat)@\(Self.home)", on: true, draft: false, newConversation: false, problem: nil, pageConversation: chat, visible: nil,
            disconnected: nil, away: nil, seq: nil, choices: []))
        _ = await host.focusInFront(requireClaim: true)
    }

    @Test func openTurnsThePageUsedLastToTheConversationAndRaisesItsWindow() async {
        let web = Web()
        let host = await opened(web)
        #expect(await host.open(location(Self.kitchen), stillWanted: { true }) == .opened)
        #expect(web.asked.withLock { $0 } == ["show \(Self.kitchen)"])
        #expect(web.raised.withLock { $0 } == ["cg:400"])
        #expect(web.pages.withLock { $0 }.isEmpty)
    }

    @Test(arguments: [true, false])
    func openGoesToANewPageWhereNoneIsOpenOrTheWindowShowsAnother(noPage: Bool) async {
        let web = Web()
        let host = await opened(web)
        if noPage { web.shown.withLock { $0 = false } } else { web.follows.withLock { $0 = false } }
        #expect(await host.open(location(Self.kitchen), stillWanted: { true }) == .requested)
        #expect(web.raised.withLock { $0 } == (noPage ? [] : ["cg:400"]))
        #expect(web.pages.withLock { $0 } == ["http://127.0.0.1:8123/at/w/\(Self.kitchen)"])
    }

    @Test func openDoesNothingWhenPiRoamDoesNotAnswerOrItIsNoLongerWanted() async {
        let web = Web()
        let host = await opened(web)
        #expect(await host.open(location(Self.kitchen), stillWanted: { false }) == .failed)
        #expect(web.asked.withLock { $0 }.isEmpty)
        web.answers.withLock { $0 = false }
        #expect(await host.open(location(Self.kitchen), stillWanted: { true }) == .failed)
        #expect(web.raised.withLock { $0 }.isEmpty)
        #expect(web.pages.withLock { $0 }.isEmpty)
    }

    @Test func openRaisesTheWindowOfThePageThatWasUsedLastOfTwo() async {
        let web = Web()
        let host = await opened(web)
        web.window.withLock { $0 = "cg:500" }
        web.page.withLock { $0 = "http://127.0.0.1:8123/w/\(Self.root)/\(Self.kitchen)" }
        host.observe(.shown(
            session: "\(Self.kitchen)@\(Self.home)", on: true, draft: false, newConversation: false, problem: nil, pageConversation: Self.kitchen,
            visible: nil, disconnected: nil, away: nil, seq: nil, choices: []))
        #expect(await host.open(location(Self.garden), stillWanted: { true }) == .opened)
        #expect(web.raised.withLock { $0 } == ["cg:500"])
    }

    @Test func aRenameIsPiRoamsToConfirm() async {
        let web = Web()
        let host = await opened(web, claiming: nil)
        #expect(await host.rename(location(Self.garden), to: "Orchard"))
        #expect(web.asked.withLock { $0 } == ["rename \(Self.garden) Orchard"])
        #expect(await host.rename(location(Self.root), to: "Orchard") == false)
        web.answers.withLock { $0 = false }
        #expect(await host.rename(location(Self.garden), to: "Orchard") == false)
    }

    @Test func picturesAreAttachedAndConversationsCanBeOpened() {
        #expect(host().takesImages)
        #expect(host().opensConversations)
    }
}
