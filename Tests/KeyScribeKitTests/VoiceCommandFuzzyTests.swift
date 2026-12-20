import Testing
@testable import KeyScribeKit

struct VoiceCommandFuzzyTests {
    private typealias App = VoiceCommandCatalog.App
    private typealias Tab = VoiceCommandCatalog.Tab
    private typealias Window = VoiceCommandCatalog.Window

    private let brave = App(name: "Brave Browser", bundleId: "com.brave.Browser")
    private let code = App(name: "Visual Studio Code", bundleId: "com.microsoft.VSCode")
    private let ghostty = App(name: "Ghostty", bundleId: "com.mitchellh.ghostty")

    private func tab(_ title: String, window: Int = 1, tab: Int = 1, url: String = "https://example.com/") -> Tab {
        Tab(browserBundleId: brave.bundleId, window: window, tab: tab, url: url, title: title)
    }

    private func window(_ title: String, id: String = "cg:1") -> Window {
        Window(bundleId: code.bundleId, appName: code.name, pid: 10, id: id, title: title)
    }

    private func resolve(
        _ transcript: String, places: [VoiceCommandPlace] = [], running: [App] = [], installed: [App] = [],
        tabs: [Tab]? = [], windows: VoiceCommandCatalog.WindowScan? = .complete([])
    ) -> VoiceCommandResolution {
        VoiceCommandResolver.resolve(transcript, catalog: VoiceCommandCatalog(
            places: places, runningApps: running, installedApps: installed, tabs: tabs, windows: windows))
    }

    @Test func aBackgroundTabIsReachedByATitleSegment() {
        let ha = tab("Settings \u{2013} Home Assistant", tab: 4)
        #expect(resolve("switch to home assistant", tabs: [tab("Inbox"), ha]) == .action(.tab(ha)))
    }

    @Test func tabsAreReadOnlyAfterWindowsMiss() {
        #expect(resolve("switch to home assistant", tabs: nil, windows: nil) == .needsWindows)
        #expect(resolve("switch to home assistant", tabs: nil) == .needsTabs(browser: nil))
        let doc = window("Home Assistant")
        #expect(resolve("switch to home assistant", tabs: nil, windows: .complete([doc])) == .action(.window(doc)))
    }

    @Test func aWindowShowingTheSameTitleBeatsItsTab() {
        let doc = window("Home Assistant")
        let ha = tab("Home Assistant")
        #expect(resolve("switch to home assistant", tabs: [ha], windows: .complete([doc])) == .action(.window(doc)))
    }

    @Test func aMisheardTabTitleSnapsToTheTab() {
        let master = tab("Season 2, Episode 4 | Taskmaster - YouTube", tab: 2)
        #expect(resolve("switch to task master", tabs: [tab("Inbox"), master]) == .action(.tab(master)))
        #expect(resolve("switch to taskmastr", tabs: [tab("Inbox"), master]) == .action(.tab(master)))
    }

    @Test func titleWordsMatchInAnyOrder() {
        let run = tab("Afternoon Run | Run | Strava", tab: 3)
        #expect(resolve("switch to strava run", tabs: [tab("Inbox"), run]) == .action(.tab(run)))
        let notes = window("Quarterly Budget Review")
        #expect(resolve("switch to quarterly review", windows: .complete([notes])) == .action(.window(notes)))
    }

    @Test func aNearMissReachesAWindow() {
        let doc = window("Keyscribe")
        #expect(resolve("switch to keyscrib", windows: .complete([doc])) == .action(.window(doc)))
    }

    @Test func aNearMissReachesAnInstalledApp() {
        #expect(resolve("open ghosty", installed: [ghostty]) == .action(.app(ghostty)))
    }

    @Test func aNearMissOnARunningAppStillBeatsTheSameMissOnATab() {
        #expect(resolve("switch to ghosty", running: [ghostty], tabs: [tab("Ghostty")]) == .action(.app(ghostty)))
    }

    @Test func farMissesStillMatchNothing() {
        #expect(resolve("switch to banana", running: [ghostty], installed: [code], tabs: [tab("Inbox")],
                        windows: .complete([window("Keyscribe")])) == .noMatch("banana"))
    }

    @Test func anAppNameHeardAsTwoWordsStillReachesTheApp() {
        let finder = App(name: "Finder", bundleId: "com.apple.finder")
        #expect(resolve("Go to find her, please.", running: [finder]) == .action(.app(finder)))
        #expect(resolve("switch to find her", running: [finder]) == .action(.app(finder)))
        #expect(resolve("open find her", installed: [finder]) == .action(.app(finder)))
        #expect(resolve("go to find out", running: [finder]) == .noMatch("find out"))
        #expect(resolve("switch to find her", installed: [finder]) == .noMatch("find her"))
        #expect(resolve("go to find her now", running: [finder]) == .noMatch("find her now"))
        let weather = App(name: "Weather", bundleId: "com.apple.weather")
        #expect(resolve("go to what her", running: [weather]) == .action(.app(weather)))
    }

    @Test func twoShortWordsDoNotJoinIntoAnAppNameTheyOnlyLookLike() {
        let apps = [
            App(name: "OneNote", bundleId: "com.microsoft.onenote.mac"), App(name: "Steam", bundleId: "com.valvesoftware.steam"),
            App(name: "FaceTime", bundleId: "com.apple.FaceTime"), App(name: "Weather", bundleId: "com.apple.weather"),
            App(name: "Preview", bundleId: "com.apple.Preview"), App(name: "Stocks", bundleId: "com.apple.stocks"),
            App(name: "iTerm", bundleId: "com.googlecode.iterm2"),
        ]
        let dashboard = tab("Sales Dashboard")
        for (phrase, target) in [("open new note", "new note"), ("switch to his team", "his team"), ("go to page time", "page time"),
                                 ("go to what here", "what here"), ("switch to task board", "task board"),
                                 ("go to pr review", "pr review"), ("go to stock x", "stock x"), ("open a term", "a term")] {
            #expect(resolve(phrase, running: apps, installed: apps, tabs: [dashboard]) == .noMatch(target), "\(phrase)")
        }
    }

    @Test func wordsThatJoinIntoAnAppNameAreNotACommandWithoutAVerb() {
        let finder = App(name: "Finder", bundleId: "com.apple.finder")
        let keynote = App(name: "Keynote", bundleId: "com.apple.iWork.Keynote")
        let dropbox = App(name: "Dropbox", bundleId: "com.getdropbox.dropbox")
        let apps = [finder, keynote, dropbox]
        for phrase in ["I need to find her", "find her", "we had a key note today", "the drop box is full",
                       "I took notes yesterday", "the daily report is ready", "where did I leave the calculator"] {
            #expect(resolve(phrase, running: apps, installed: apps) == .notACommand, "\(phrase)")
        }
        #expect(resolve("go to key note", running: apps) == .action(.app(keynote)))
        #expect(resolve("open drop box", installed: apps) == .action(.app(dropbox)))
    }

    @Test func tabsTiedOnTitleInOneBrowserGoToTheLeftmost() {
        let first = tab("Login - oMLX Admin", tab: 1)
        let second = tab("Dashboard - oMLX Admin", tab: 2)
        #expect(resolve("switch to omlx admin", tabs: [second, first]) == .action(.tab(first)))
    }

    @Test func aTabCandidateHasAStableIdentityAndNamesItsSite() {
        let ha = tab("Home Assistant", window: 2, tab: 7, url: "https://www.home.example.com/config")
        #expect(VoiceCommandCandidate.tab(ha).identity == "tab:com.brave.Browser:2:7:https://www.home.example.com/config")
        #expect(VoiceCommandCandidate.tab(ha).name == "Home Assistant")
        #expect(VoiceCommandCandidate.tab(ha).detail(appName: { $0 == "com.brave.Browser" ? "Brave" : nil }, among: [])
                == "Brave \u{00B7} home.example.com")
    }

    @Test func aChosenTabResolvesToFocusingIt() {
        let ha = tab("Home Assistant")
        #expect(VoiceCommandResolver.resolve(.tab(ha), text: "", reach: .opening, catalog: VoiceCommandCatalog()) == .action(.tab(ha)))
    }
}
