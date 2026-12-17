import Testing
@testable import KeyScribeKit

struct ModelPreparationTests {
    enum Step: Equatable {
        case relaunch(osBuild: String)
        case select(String)
        case idle
        case prepared(String)
        case preparationFailed(String)
        case watchdog(String)
        case lateLoad(String)
        case removed(String)
        case evicted(String)
        case press
        case standInLoadFails
        case commit
    }

    struct World {
        var osBuild = "25A100"
        var compiled: Set<String> = []
        var loaded: Set<String> = []
        var selected = "whisper"
        var installed: Set<String> = ["whisper", "whisper-small-en", "parakeet-ultra", "parakeet-unified-en", "apple"]
        var heavy: Set<String> = []
        var state = ModelPreparation()
        var take: (selected: String, standIn: String?, standInFailed: Bool)?
        var log: [String] = []

        func ready(_ id: String) -> Bool {
            guard let info = SpeechModelCatalog.entry(for: id), info.kind.compilesCoreMLModels else { return true }
            return loaded.contains(id) || compiled.contains(id)
        }

        func rate(_ id: String) -> Int { SpeechModelCatalog.entry(for: id)?.kind == .qwen3asr ? 24000 : 16000 }

        var candidates: [ModelPreparation.Candidate] {
            SpeechModelCatalog.all.map { info in
                ModelPreparation.Candidate(
                    id: info.id, usable: installed.contains(info.id), ready: ready(info.id),
                    loaded: loaded.contains(info.id),
                    readsCapture: info.kind == .apple || rate(info.id) == rate(selected), heavy: heavy.contains(info.id))
            }
        }

        mutating func apply(_ step: Step) {
            switch step {
            case .relaunch(let build):
                if build != osBuild { compiled = [] }
                osBuild = build
                loaded = []
                state = ModelPreparation()
            case .select(let id):
                selected = id
            case .idle:
                guard installed.contains(selected), state.shouldPrepare(selected, ready: ready(selected)) else { return }
                state.start(selected)
                log.append("prepare \(selected)")
            case .prepared(let id):
                compiled.insert(id)
                loaded.insert(id)
                if state.running == id { state.finish(id, succeeded: true) }
            case .preparationFailed(let id), .watchdog(let id):
                if state.running == id { state.finish(id, succeeded: false) }
            case .lateLoad(let id):
                compiled.insert(id)
                loaded.insert(id)
            case .removed(let id):
                installed.remove(id)
                compiled.remove(id)
                loaded.remove(id)
            case .evicted(let id):
                loaded.remove(id)
            case .press:
                let standIn = ModelPreparation.standIn(for: selected, ready: ready(selected), candidates: candidates)
                take = (selected, standIn, false)
            case .standInLoadFails:
                take?.standInFailed = true
            case .commit:
                guard let take else { return }
                switch state.commitLoad(selected: take.selected, standIn: take.standIn, standInFailed: take.standInFailed) {
                case .standIn(let id):
                    loaded.insert(id)
                    log.append("take \(id)")
                case .awaitPreparation:
                    log.append("await \(take.selected)")
                case .load:
                    loaded.insert(take.selected)
                    log.append("load \(take.selected)")
                }
                self.take = nil
            }
        }
    }

    struct Ordering: Sendable, CustomTestStringConvertible {
        let name: String
        var compiled: Set<String> = ["parakeet-ultra", "parakeet-unified-en"]
        var heavy: Set<String> = []
        var extraInstalled: Set<String> = []
        let steps: [Step]
        let expected: [String]
        var testDescription: String { name }
    }

    static let orderings: [Ordering] = [
        Ordering(name: "compiled on this build: no preparation, the take uses it",
                 compiled: ["whisper", "parakeet-ultra"], steps: [.idle, .press, .commit], expected: ["load whisper"]),
        Ordering(name: "first launch: a take before the preparation starts borrows a model",
                 steps: [.press, .commit, .idle, .press, .commit],
                 expected: ["take parakeet-ultra", "prepare whisper", "take parakeet-ultra"]),
        Ordering(name: "a take after the preparation uses the model",
                 steps: [.idle, .prepared("whisper"), .press, .commit, .idle],
                 expected: ["prepare whisper", "load whisper"]),
        Ordering(name: "a failed preparation is not retried and takes keep borrowing",
                 steps: [.idle, .preparationFailed("whisper"), .idle, .press, .commit],
                 expected: ["prepare whisper", "take parakeet-ultra"]),
        Ordering(name: "a watchdog ends the preparation and a late load still makes the model ready",
                 steps: [.idle, .watchdog("whisper"), .press, .commit, .lateLoad("whisper"), .press, .commit, .idle],
                 expected: ["prepare whisper", "take parakeet-ultra", "load whisper"]),
        Ordering(name: "after an OS update nothing compiled on the old build counts, so the take waits",
                 compiled: ["whisper", "parakeet-ultra"],
                 steps: [.relaunch(osBuild: "25B200"), .idle, .press, .commit, .prepared("whisper"), .press, .commit],
                 expected: ["prepare whisper", "await whisper", "load whisper"]),
        Ordering(name: "a relaunch on the same build after a failure prepares again",
                 steps: [.idle, .preparationFailed("whisper"), .relaunch(osBuild: "25A100"), .idle],
                 expected: ["prepare whisper", "prepare whisper"]),
        Ordering(name: "switching away during the preparation: the new model runs and the preparation still counts",
                 steps: [.idle, .select("parakeet-ultra"), .press, .commit, .prepared("whisper"), .select("whisper"),
                         .idle, .press, .commit],
                 expected: ["prepare whisper", "load parakeet-ultra", "load whisper"]),
        Ordering(name: "switching to another slow model waits for the running preparation",
                 steps: [.idle, .select("whisper-small-en"), .idle, .press, .commit, .prepared("whisper"), .idle,
                         .press, .commit, .prepared("whisper-small-en"), .press, .commit],
                 expected: ["prepare whisper", "take parakeet-ultra", "prepare whisper-small-en", "take whisper",
                            "load whisper-small-en"]),
        Ordering(name: "a loaded model stands in before a more accurate one",
                 steps: [.select("whisper-small-en"), .lateLoad("parakeet-unified-en"), .press, .commit],
                 expected: ["take parakeet-unified-en"]),
        Ordering(name: "an English-only model never stands in for a multilingual one",
                 steps: [.removed("parakeet-ultra"), .idle, .press, .commit],
                 expected: ["prepare whisper", "await whisper"]),
        Ordering(name: "a model heavy on this Mac never stands in",
                 compiled: ["parakeet-ultra", "parakeet"], heavy: ["parakeet-ultra"], extraInstalled: ["parakeet"],
                 steps: [.idle, .press, .commit], expected: ["prepare whisper", "take parakeet"]),
        Ordering(name: "a model removed after its preparation is not prepared while it is not installed",
                 steps: [.idle, .prepared("whisper"), .removed("whisper"), .idle], expected: ["prepare whisper"]),
        Ordering(name: "a stand-in whose load fails hands the take to the preparing model",
                 steps: [.idle, .press, .standInLoadFails, .commit], expected: ["prepare whisper", "await whisper"]),
        Ordering(name: "a stand-in whose load fails with no preparation running loads the selected model",
                 steps: [.press, .standInLoadFails, .commit], expected: ["load whisper"]),
        Ordering(name: "an English model may borrow Apple Speech",
                 steps: [.select("whisper-small-en"), .removed("parakeet-ultra"), .removed("parakeet-unified-en"),
                         .press, .commit],
                 expected: ["take apple"]),
        Ordering(name: "evicting the stand-in does not stop it standing in",
                 steps: [.press, .commit, .evicted("parakeet-ultra"), .press, .commit],
                 expected: ["take parakeet-ultra", "take parakeet-ultra"]),
    ]

    @Test(arguments: orderings)
    func eventOrderings(_ ordering: Ordering) {
        var world = World()
        world.compiled = ordering.compiled
        world.heavy = ordering.heavy
        world.installed.formUnion(ordering.extraInstalled)
        for step in ordering.steps { world.apply(step) }
        #expect(world.log == ordering.expected)
    }

    enum Outcome: CaseIterable, Sendable { case success, failure, watchdog }

    struct Cell: Sendable, CustomTestStringConvertible {
        let outcome: Outcome
        let press: Int
        let commit: Int
        let standInInstalled: Bool
        let standInFails: Bool
        var testDescription: String {
            "\(outcome) press@\(press) commit@\(commit) standIn=\(standInInstalled) fails=\(standInFails)"
        }
    }

    static let grid: [Cell] = Outcome.allCases.flatMap { outcome in
        (0...2).flatMap { press in
            (press...2).flatMap { commit in
                [true, false].flatMap { installed in
                    [false, true].map { fails in
                        Cell(outcome: outcome, press: press, commit: commit, standInInstalled: installed, standInFails: fails)
                    }
                }
            }
        }
    }

    @Test(arguments: grid)
    func pressAndCommitAroundThePreparation(_ cell: Cell) {
        var world = World()
        world.compiled = cell.standInInstalled ? ["parakeet-ultra"] : []
        world.installed = cell.standInInstalled ? ["whisper", "parakeet-ultra"] : ["whisper"]
        let end: Step = switch cell.outcome {
        case .success: .prepared("whisper")
        case .failure: .preparationFailed("whisper")
        case .watchdog: .watchdog("whisper")
        }
        for position in 0...2 {
            if position == 1 { world.apply(.idle) }
            if position == 2 { world.apply(end) }
            if cell.press == position {
                world.apply(.press)
                if cell.standInFails { world.apply(.standInLoadFails) }
            }
            if cell.commit == position { world.apply(.commit) }
        }

        let readyAtPress = cell.press == 2 && cell.outcome == .success
        let take = if !readyAtPress && cell.standInInstalled && !cell.standInFails {
            "take parakeet-ultra"
        } else if cell.commit == 1 {
            "await whisper"
        } else {
            "load whisper"
        }
        let loadedBeforePreparation = cell.commit == 0 && take == "load whisper"
        let expected = loadedBeforePreparation ? [take] : cell.commit == 0 ? [take, "prepare whisper"] : ["prepare whisper", take]
        #expect(world.log == expected)
        #expect(world.state.running == nil)
        #expect(world.state.failed == (cell.outcome == .success || loadedBeforePreparation ? [] : ["whisper"]))
    }

    @Test func theStandInMustTakeTheCapturedAudio() {
        func candidate(_ id: String, reads: Bool = true, usable: Bool = true, ready: Bool = true) -> ModelPreparation.Candidate {
            .init(id: id, usable: usable, ready: ready, loaded: false, readsCapture: reads, heavy: false)
        }
        func take(_ candidates: [ModelPreparation.Candidate]) -> String? {
            ModelPreparation.standIn(for: "whisper", ready: false, candidates: candidates)
        }
        #expect(take([candidate("qwen3-asr-1.7b", reads: false)]) == nil)
        #expect(take([candidate("qwen3-asr-1.7b", reads: false), candidate("parakeet")]) == "parakeet")
        #expect(take([candidate("parakeet", usable: false)]) == nil)
        #expect(take([candidate("parakeet", ready: false)]) == nil)
        #expect(take([candidate("whisper")]) == nil)
        #expect(take([candidate("parakeet"), candidate("parakeet-ultra")]) == "parakeet-ultra")
        #expect(ModelPreparation.standIn(for: "whisper", ready: true, candidates: [candidate("parakeet")]) == nil)
        #expect(ModelPreparation.standIn(for: "parakeet-ultra", ready: false, candidates: [candidate("parakeet")]) == nil)
    }
}
