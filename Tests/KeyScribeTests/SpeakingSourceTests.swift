import AppKit
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@MainActor
struct SpeakingSourceTests {
    private func panel() -> SpeakingHUDController {
        SpeakingHUDController(
            escape: FakeChordRegistrar(), defaults: UserDefaults(suiteName: "speaking-source-\(UUID().uuidString)")!, displays: .unfocused)
    }

    @MainActor private final class Opener {
        var calls = 0
        var wanted: [@MainActor @Sendable () -> Bool] = []
        var answer: CheckedContinuation<SpeakingSourceOpen, Never>?

        func open(_ stillWanted: @escaping @MainActor @Sendable () -> Bool) async -> SpeakingSourceOpen {
            calls += 1
            wanted.append(stillWanted)
            return await withCheckedContinuation { answer = $0 }
        }

        func finish(_ result: SpeakingSourceOpen) {
            answer?.resume(returning: result)
            answer = nil
        }
    }

    private static let partial = "Couldn\u{2019}t select its tmux pane"

    @Test func aPanelWithoutADestinationHasAPlainTitle() {
        let hud = panel()
        defer { hud.hide() }
        hud.show(name: "keyscribe blue", summary: "Done.")
        #expect(hud.source == nil)
    }

    @Test func theTitleSaysWhatAClickDoes() {
        let source = SpeakingSource(title: "keyscribe blue")
        #expect(source.label == "Open conversation \u{201C}keyscribe blue\u{201D}")
        #expect(source.help.hasPrefix("Open \u{201C}keyscribe blue\u{201D}. If it can\u{2019}t be selected, "))
        #expect(source.help.hasSuffix(" may bring its app forward."))
    }

    @Test func anOfferReachesOnlyTheResultItWasMadeFor() {
        let hud = panel()
        defer { hud.hide() }
        hud.show(name: "keyscribe blue", summary: "Done.")
        let first = hud.shown
        hud.show(name: "backend", summary: "Failed.")
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: first) { _ in .opened }
        #expect(hud.source == nil)
        hud.offer(SpeakingSource(title: "backend"), for: hud.shown) { _ in .opened }
        #expect(hud.source?.title == "backend")
    }

    @Test func repeatClicksWhileOpeningAskOnce() async {
        let hud = panel()
        defer { hud.hide() }
        let opener = Opener()
        hud.show(name: "keyscribe blue", summary: "Done.")
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: hud.shown, opening: { await opener.open($0) })
        hud.openSource()
        hud.openSource()
        await waitFor { opener.calls == 1 }
        hud.openSource()
        #expect(opener.calls == 1)
        opener.finish(.opened)
        await waitFor { !hud.isOpeningSource }
        hud.openSource()
        await waitFor { opener.calls == 2 }
        #expect(opener.calls == 2)
        opener.finish(.opened)
    }

    @Test func aQuickOpenLeavesTheStatusAlone() async {
        let hud = panel()
        defer { hud.hide() }
        hud.openingFeedbackDelay = .seconds(30)
        hud.show(name: "keyscribe blue", summary: "Done.")
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: hud.shown) { _ in .opened }
        hud.openSource()
        await waitFor { !hud.isOpeningSource }
        #expect(hud.status == SpeakingHUDLayout.withEscape)
    }

    @Test func aSlowOpenSaysItIsOpeningAndThenReturnsToThePlaybackStatus() async {
        let hud = panel()
        defer { hud.hide() }
        hud.openingFeedbackDelay = .zero
        let opener = Opener()
        hud.show(name: "keyscribe blue", summary: "Done.")
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: hud.shown, opening: { await opener.open($0) })
        hud.openSource()
        await waitFor { hud.status == SpeakingSource.opening }
        #expect(hud.status == SpeakingSource.opening)
        opener.finish(.opened)
        await waitFor { !hud.isOpeningSource }
        #expect(hud.status == SpeakingHUDLayout.withEscape)
    }

    @Test func whatHappenedIsShownAndAnnouncedOnceAndTheTitleCanBeClickedAgain() async {
        let hud = panel()
        defer { hud.hide() }
        var announced: [String] = []
        hud.announce = { announced.append($0) }
        let opener = Opener()
        hud.show(name: "keyscribe blue", summary: "Done.")
        announced = []
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: hud.shown, opening: { await opener.open($0) })
        hud.openSource()
        await waitFor { opener.calls == 1 }
        opener.finish(.reported(.init(Self.partial)))
        await waitFor { !hud.isOpeningSource }
        #expect(hud.status == Self.partial)
        #expect(announced == [Self.partial])
        #expect(hud.source != nil)
        hud.openSource()
        await waitFor { opener.calls == 2 }
        #expect(opener.calls == 2)
        opener.finish(.opened)
        await waitFor { !hud.isOpeningSource }
        #expect(hud.status == SpeakingHUDLayout.withEscape)
        #expect(announced == [Self.partial])
    }

    @Test func anAppThatCameForwardIsNamedOnItsOwnLineAndAnnouncedInFull() async {
        let hud = panel()
        defer { hud.hide() }
        var announced: [String] = []
        hud.announce = { announced.append($0) }
        hud.show(name: "keyscribe blue", summary: "Done.")
        announced = []
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: hud.shown) { _ in
            SpeakingSources.conversation(.app("Visual Studio Code - Insiders"), listed: true)
        }
        hud.openSource()
        await waitFor { !hud.isOpeningSource }
        #expect(hud.status == "Tab not selected")
        #expect(hud.note?.app == "Visual Studio Code - Insiders")
        #expect(announced == ["Brought Visual Studio Code - Insiders forward. Couldn\u{2019}t select the tab."])
        #expect(hud.statusHelp == "Brought Visual Studio Code - Insiders forward. Couldn\u{2019}t select the tab.")
    }

    @Test func playbackChangesKeepAReportReadableUntilItClears() async {
        let hud = panel()
        defer { hud.hide() }
        hud.show(name: "keyscribe blue", summary: "Done.", answer: true, preparing: true)
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: hud.shown) { _ in .reported(.init(Self.partial)) }
        hud.openSource()
        await waitFor { !hud.isOpeningSource }
        hud.speaking()
        #expect(hud.status == Self.partial)
        hud.finished()
        #expect(hud.status == Self.partial)
        hud.feedbackTimeout = .zero
        hud.openSource()
        await waitFor { hud.status == SpeakingHUDLayout.finishedWithEscape }
        #expect(hud.status == SpeakingHUDLayout.finishedWithEscape)
    }

    @Test(arguments: [false, true], [
        SpeakingNote("No access to select it in Visual Studio Code"),
        SpeakingSources.conversation(.app("Visual Studio Code"), listed: true).note!,
        SpeakingSources.conversation(.app("Visual Studio Code - Insiders"), listed: true).note!,
        SpeakingSources.conversation(.unsupported("Visual Studio Code - Insiders Preview Edition for Teams"), listed: true).note!,
        SpeakingNote("The page could not be changed because another window is holding it open right now, so try again shortly."),
        SpeakingNote("Couldn\u{2019}t confirm its tmux pane"),
        SpeakingNote("Asked Ultimate to open it"),
        SpeakingNote("Couldn\u{2019}t confirm it opened"),
    ])
    func feedbackNeverMovesTheControls(_ answer: Bool, _ note: SpeakingNote) async throws {
        let hud = panel()
        defer { hud.hide() }
        hud.show(name: "keyscribe blue", summary: "Done.", answer: answer)
        hud.offer(SpeakingSource(title: "keyscribe blue"), for: hud.shown) { _ in .reported(note) }
        let before = try #require(hud.panelFrame)
        let rowBefore = hud.rowHeight
        hud.openSource()
        await waitFor { !hud.isOpeningSource }
        #expect(hud.note == note)
        #expect(hud.rowHeight == rowBefore)
        #expect(hud.panelFrame == before)
    }

    private static let wrapping = "release notes for the spring launch, second draft"

    @Test(arguments: [false, true])
    func aConversationOfferedAfterThePanelShowsDoesNotMoveTheControls(_ textOnly: Bool) throws {
        let hud = panel()
        defer { hud.hide() }
        if textOnly {
            hud.showText(name: Self.wrapping, text: "Done.", awaitingSource: true)
        } else {
            hud.show(name: Self.wrapping, summary: "Done.", awaitingSource: true)
        }
        let before = try #require(hud.panelFrame)
        let rowBefore = hud.rowHeight
        hud.offer(SpeakingSource(title: Self.wrapping), for: hud.shown) { _ in .opened }
        #expect(hud.source != nil)
        #expect(hud.rowHeight == rowBefore)
        #expect(hud.panelFrame == before)
    }

    @Test func theArrowArrivingNeverWrapsTheTitleOntoAnotherLine() {
        let hud = panel()
        defer { hud.hide() }
        var moved: [String] = []
        for length in 20...90 {
            let name = String(String(repeating: "release notes ", count: 8).prefix(length))
            hud.showText(name: name, text: "Done.", awaitingSource: true)
            let before = hud.rowHeight
            hud.offer(SpeakingSource(title: name), for: hud.shown) { _ in .opened }
            if hud.rowHeight != before { moved.append(name) }
        }
        #expect(moved.isEmpty)
    }

    @Test(arguments: [140.0, 182.0], ["", "-", " \u{2014}", "\u{2013}", " "])
    func theArrowNeverTakesALineOfItsOwn(_ width: Double, _ ending: String) {
        var alone: [String] = []
        for length in 1...60 {
            let name = String(String(repeating: "release notes ", count: 6).prefix(length)) + ending
            let text = NSTextStorage(
                string: name + SpeakingHUDLayout.arrowJoiner + "\u{2197}",
                attributes: [.font: HUDState.titleFont])
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            text.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            var lastLine = NSRange()
            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, range, _ in
                lastLine = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            }
            let last = (text.string as NSString).substring(with: lastLine)
            if last.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: SpeakingHUDLayout.arrowJoiner + "\u{2197}"))).isEmpty {
                alone.append(name)
            }
        }
        #expect(alone.isEmpty)
    }

    @Test(arguments: [false, true])
    func aLongTitleTakesAtMostTwoLines(_ linked: Bool) {
        let hud = panel()
        defer { hud.hide() }
        let long = "Speaking HUD: verify source navigation for agent replies across terminals and desktop hosts"
        var heights: [CGFloat] = []
        for name in ["release", "release notes release", long] {
            hud.showText(name: name, text: "Done.", awaitingSource: linked)
            if linked { hud.offer(SpeakingSource(title: name), for: hud.shown) { _ in .opened } }
            heights.append(hud.rowHeight)
        }
        #expect(heights[0] < heights[1])
        #expect(heights[1] == heights[2])
    }

    @Test func aResultWithNoPossibleSourceKeepsItsOwnStatusHeight() {
        let hud = panel()
        defer { hud.hide() }
        hud.showText(name: Self.wrapping, text: "Done.")
        let plain = hud.rowHeight
        hud.showText(name: Self.wrapping, text: "Done.", awaitingSource: true)
        #expect(hud.rowHeight > plain)
        hud.showText(name: Self.wrapping, text: "Done.")
        #expect(hud.rowHeight == plain)
    }

    enum OpenStage: CaseIterable, Sendable { case offered, opening, slow, reported }
    enum OpenEvent: CaseIterable, Sendable { case click, stop, close, dictation, replace, hide, autoClose }

    @Test(arguments: OpenStage.allCases, OpenEvent.allCases)
    func everyEventInEveryStageOfAnOpen(_ stage: OpenStage, _ event: OpenEvent) async {
        let hud = panel()
        defer { hud.hide() }
        var stopped = 0
        var closed = 0
        hud.onStop = { stopped += 1 }
        hud.onClose = { [weak hud] in
            closed += 1
            if event == .autoClose { hud?.hide() }
        }
        hud.voiceOverRunning = { false }
        hud.openingFeedbackDelay = stage == .slow ? .zero : .seconds(30)
        let opener = Opener()
        hud.show(name: "api", summary: "Done.")
        hud.offer(SpeakingSource(title: "api"), for: hud.shown, opening: { await opener.open($0) })
        if stage != .offered {
            hud.openSource()
            await waitFor { opener.calls == 1 }
        }
        if stage == .slow { await waitFor { hud.status == SpeakingSource.opening } }
        if stage == .reported {
            opener.finish(.reported(.init(Self.partial)))
            await waitFor { hud.status == Self.partial }
            hud.openingFeedbackDelay = .seconds(30)
        }
        let pending = stage == .opening || stage == .slow
        let wanted = opener.wanted.first

        switch event {
        case .click: hud.openSource()
        case .stop: hud.stop()
        case .close: hud.close()
        case .dictation: hud.withdrawSourceOpen()
        case .replace: hud.show(name: "docs", summary: "Next.")
        case .hide: hud.hide()
        case .autoClose:
            hud.readingTime = { _ in .zero }
            hud.finished()
            await waitFor { closed == 1 }
        }

        switch event {
        case .click:
            let expected = stage == .reported ? 2 : 1
            await waitFor { opener.calls == expected }
            #expect(opener.calls == expected)
            #expect(hud.isOpeningSource)
            #expect(hud.status == (stage == .slow ? SpeakingSource.opening : SpeakingHUDLayout.withEscape))
            opener.finish(.opened)
            await waitFor { !hud.isOpeningSource }
            #expect(hud.status == SpeakingHUDLayout.withEscape)
        case .stop, .close, .dictation:
            #expect(!hud.isOpeningSource)
            #expect(hud.source != nil)
            #expect(stopped == (event == .stop ? 1 : 0))
            #expect(closed == (event == .close ? 1 : 0))
            if pending { #expect(wanted?() == false) }
        case .replace, .hide, .autoClose:
            #expect(closed == (event == .autoClose ? 1 : 0))
            #expect(hud.source == nil)
            #expect(hud.status != Self.partial)
            if pending { #expect(wanted?() == true) }
        }
        if pending, event != .click {
            opener.finish(.reported(.init(Self.partial)))
            await hud.openTask?.value
            #expect(hud.status != Self.partial)
            #expect(hud.status != SpeakingSource.opening)
            #expect(opener.calls == 1)
            #expect(!hud.isOpeningSource)
        }
    }

    @Test(arguments: [false, true])
    func dismissingTheNextResultLeavesTheLastOnesOpenToFinish(_ close: Bool) async {
        let hud = panel()
        defer { hud.hide() }
        let first = Opener()
        hud.show(name: "api", summary: "Done.")
        hud.offer(SpeakingSource(title: "api"), for: hud.shown, opening: { await first.open($0) })
        hud.openSource()
        await waitFor { first.calls == 1 }
        hud.show(name: "docs", summary: "Next.")
        if close { hud.close() } else { hud.stop() }
        #expect(first.wanted[0]())
        hud.withdrawSourceOpen()
        #expect(first.wanted[0]() == false)
        first.finish(.opened)
    }

    @Test func aNewResultCanBeOpenedWhileTheLastOneIsStillOpening() async {
        let hud = panel()
        defer { hud.hide() }
        let first = Opener()
        let second = Opener()
        hud.show(name: "api", summary: "Done.")
        hud.offer(SpeakingSource(title: "api"), for: hud.shown, opening: { await first.open($0) })
        hud.openSource()
        await waitFor { first.calls == 1 }
        hud.show(name: "docs", summary: "Next.")
        hud.offer(SpeakingSource(title: "docs"), for: hud.shown, opening: { await second.open($0) })
        hud.openSource()
        await waitFor { second.calls == 1 }
        #expect(first.wanted[0]() == false)
        #expect(second.wanted[0]())
        first.finish(.opened)
        #expect(hud.isOpeningSource)
        second.finish(.reported(.init(Self.partial)))
        await waitFor { hud.status == Self.partial }
        #expect(hud.status == Self.partial)
    }
}

@MainActor
struct SpeakingSourceRoutesTests {
    @Test(arguments: [
        (AgentFocusResult.exact, true, SpeakingSourceOpen.opened),
        (.requested("bb"), true, .reported(.init("Asked bb to open it"))),
        (.app("Ghostty"), true, .reported(SpeakingNote(text: "Tab not selected", app: "Ghostty", spoken: "Brought Ghostty forward. Couldn\u{2019}t select the tab."))),
        (.app("WezTerm", noun: "pane"), true, .reported(SpeakingNote(text: "Pane not selected", app: "WezTerm", spoken: "Brought WezTerm forward. Couldn\u{2019}t select the pane."))),
        (.pane(app: "Ghostty", multiplexer: "tmux", uncertain: false), true, .reported(.init("Couldn\u{2019}t select its tmux pane"))),
        (.pane(app: "Ghostty", multiplexer: "tmux", uncertain: true), true, .reported(.init("Couldn\u{2019}t confirm its tmux pane"))),
        (.unsupported("Ghostty"), true, .reported(SpeakingNote(text: "Tab not selected", app: "Ghostty", spoken: "Brought Ghostty forward. Couldn\u{2019}t select the tab."))),
        (.app("Rex", noun: "session"), true, .reported(SpeakingNote(text: "Session not selected", app: "Rex", spoken: "Brought Rex forward. Couldn\u{2019}t select the session."))),
        (.unsupported("WezTerm", noun: "pane"), true, .reported(SpeakingNote(text: "Pane not selected", app: "WezTerm", spoken: "Brought WezTerm forward. Couldn\u{2019}t select the pane."))),
        (.connectorOutdated("WezTerm", noun: "pane"), true, .reported(SpeakingNote(text: "Pane not selected", app: "WezTerm", spoken: "Brought WezTerm forward. Couldn\u{2019}t select the pane."))),
        (.notAllowed("Terminal"), true, .reported(.init("No access to select it in Terminal"))),
        (.refused("bb no longer lists this thread."), true, .reported(.init("bb no longer lists this thread."))),
        (.none, true, .reported(.init("Couldn\u{2019}t confirm it opened"))),
        (.none, false, .reported(.init("This conversation has ended"))),
    ])
    func eachOutcomeSaysWhatHappened(_ result: AgentFocusResult, _ listed: Bool, _ expected: SpeakingSourceOpen) {
        #expect(SpeakingSources.conversation(result, listed: listed) == expected)
    }
}
