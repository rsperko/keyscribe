import Testing
@testable import KeyScribeKit

struct ModelPreparationTests {
    enum Install: CaseIterable, Sendable { case incomplete, complete }
    enum Outcome: CaseIterable, Sendable { case success, failure, watchdog }

    struct World {
        var compiled: Set<String> = []
        var selected = "whisper"
        var installed: Set<String> = ["whisper"]
        var appleUsable = true
        var install = Install.complete
        var state = ModelPreparation()
        var take: (selected: String, standIn: Bool, standInFails: Bool)?
        var waiting: (selected: String, standInUsable: Bool)?
        var log: [String] = []

        func ready(_ id: String) -> Bool { compiled.contains(id) }

        mutating func idle() {
            guard installed.contains(selected), state.shouldPrepare(selected, ready: ready(selected)) else { return }
            state.start(selected)
            log.append("prepare \(selected)")
        }

        mutating func end(_ outcome: Outcome) {
            guard let id = state.running else { return }
            state.finish(id, succeeded: outcome == .success)
            if outcome == .success { compiled.insert(id) } else if outcome == .failure, install == .complete { log.append("test \(id)") }
            guard let waiting else { return }
            self.waiting = nil
            switch ModelPreparation.afterPreparation(succeeded: outcome == .success, standInUsable: waiting.standInUsable) {
            case .load: loadSelected(waiting.selected)
            case .standIn: log.append("take apple")
            case .notReady: log.append("not ready \(waiting.selected)")
            }
        }

        mutating func loadSelected(_ id: String) {
            compiled.insert(id)
            log.append("load \(id)")
        }

        mutating func press(standInFails: Bool = false) {
            let borrows = ModelPreparation.borrowsStandIn(selected: selected, ready: ready(selected), standInUsable: appleUsable)
            take = (selected, borrows, standInFails)
        }

        mutating func commit() {
            guard let take else { return }
            self.take = nil
            let standInUsed = take.standIn && !take.standInFails
            switch state.commitLoad(selected: take.selected, standIn: standInUsed, ready: ready(take.selected)) {
            case .standIn: log.append("take apple")
            case .awaitPreparation: waiting = (take.selected, appleUsable && !take.standIn)
            case .preparationFailed:
                switch ModelPreparation.afterPreparation(succeeded: false, standInUsable: appleUsable && !take.standIn) {
                case .standIn: log.append("take apple")
                default: log.append("not ready \(take.selected)")
                }
            case .load: loadSelected(take.selected)
            }
        }
    }

    struct Cell: Sendable, CustomTestStringConvertible {
        let appleUsable: Bool
        let install: Install
        let outcome: Outcome
        let press: Int
        let commit: Int
        let appleFails: Bool
        var testDescription: String {
            "apple=\(appleUsable) \(install) \(outcome) press@\(press) commit@\(commit) appleFails=\(appleFails)"
        }
    }

    static let grid: [Cell] = [true, false].flatMap { apple in
        Install.allCases.flatMap { install in
            Outcome.allCases.flatMap { outcome in
                (0...2).flatMap { press in
                    (press...2).flatMap { commit in
                        (apple ? [false, true] : [false]).map { fails in
                            Cell(appleUsable: apple, install: install, outcome: outcome, press: press, commit: commit,
                                 appleFails: fails)
                        }
                    }
                }
            }
        }
    }

    @Test(arguments: grid)
    func pressAndCommitAroundThePreparation(_ cell: Cell) {
        var world = World()
        world.appleUsable = cell.appleUsable
        world.install = cell.install
        let end: Outcome = cell.outcome
        for position in 0...2 {
            if position == 1 { world.idle() }
            if position == 2 { world.end(end) }
            if cell.press == position { world.press(standInFails: cell.appleFails) }
            if cell.commit == position { world.commit() }
        }
        world.press()
        world.commit()

        let readyAtPress = cell.press == 2 && cell.outcome == .success
        let borrows = !readyAtPress && cell.appleUsable
        var expected: [String] = []
        let loadsBeforePreparation = cell.commit == 0 && !(borrows && !cell.appleFails)
        let failedAfterward = cell.outcome != .success && !loadsBeforePreparation
        if cell.commit == 0 { expected.append(borrows && !cell.appleFails ? "take apple" : "load whisper") }
        if !loadsBeforePreparation {
            expected.append("prepare whisper")
            let health = cell.outcome == .failure && cell.install == .complete ? ["test whisper"] : []
            if cell.commit == 1 {
                if borrows && !cell.appleFails {
                    expected += ["take apple"] + health
                } else {
                    let afterWait = cell.outcome == .success ? "load whisper"
                        : cell.appleUsable && !borrows ? "take apple" : "not ready whisper"
                    expected += health + [afterWait]
                }
            } else {
                expected += health
                if cell.commit == 2 {
                    expected.append(borrows && !cell.appleFails ? "take apple"
                        : cell.outcome == .success ? "load whisper" : "not ready whisper")
                }
            }
        }
        expected.append(!failedAfterward ? "load whisper" : cell.appleUsable ? "take apple" : "not ready whisper")
        #expect(world.log == expected)
        #expect(world.state.running == nil)
        #expect(world.take == nil && world.waiting == nil)
    }

    @Test(arguments: ["whisper", "parakeet-ultra"], [false, true])
    func standInDownloadsOnlyForASlowModelWhenUsableMissingAndNotAsked(selected: String, usable: Bool) {
        for installed in [false, true] {
            for asked in [false, true] {
                #expect(ModelPreparation.downloadsStandIn(
                    selected: selected, standInUsable: usable, standInInstalled: installed, alreadyAsked: asked
                ) == (selected == "whisper" && usable && !installed && !asked),
                "installed=\(installed) asked=\(asked)")
            }
        }
    }

    @Test func onlyASlowModelThatIsNotReadyBorrows() {
        #expect(ModelPreparation.borrowsStandIn(selected: "whisper", ready: false, standInUsable: true))
        #expect(ModelPreparation.borrowsStandIn(selected: "whisper", ready: nil, standInUsable: true))
        #expect(!ModelPreparation.borrowsStandIn(selected: "whisper", ready: true, standInUsable: true))
        #expect(!ModelPreparation.borrowsStandIn(selected: "whisper", ready: false, standInUsable: false))
        #expect(!ModelPreparation.borrowsStandIn(selected: "parakeet-ultra", ready: false, standInUsable: true))
        #expect(ModelPreparation.borrowsStandIn(selected: "whisper-small-en", ready: false, standInUsable: true))
    }

    @Test func aSwitchDuringThePreparationPreparesTheOtherSlowModelOnlyAfterIt() {
        var state = ModelPreparation()
        #expect(state.shouldPrepare("whisper", ready: false))
        state.start("whisper")
        #expect(!state.shouldPrepare("whisper-small-en", ready: false))
        #expect(state.commitLoad(selected: "whisper-small-en", standIn: false, ready: false) == .load)
        state.finish("whisper", succeeded: true)
        #expect(state.shouldPrepare("whisper-small-en", ready: false))
        #expect(!state.shouldPrepare("parakeet-ultra", ready: false))
        state.start("whisper-small-en")
        state.finish("whisper-small-en", succeeded: false)
        #expect(!state.shouldPrepare("whisper-small-en", ready: false))
        #expect(state.failed == ["whisper-small-en"])
        #expect(state.commitLoad(selected: "whisper-small-en", standIn: false, ready: false) == .preparationFailed)
        #expect(state.commitLoad(selected: "whisper-small-en", standIn: false, ready: true) == .load)
        #expect(state.commitLoad(selected: "whisper-small-en", standIn: true, ready: false) == .standIn)
    }
}
