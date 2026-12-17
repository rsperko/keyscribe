import Testing
@testable import KeyScribeKit

struct ModelPreparationTests {
    enum Step: Equatable {
        case relaunch(osBuild: String)
        case select(String)
        case idle
        case loaded(String)
        case failed(String)
        case removed(String)
        case commit
    }

    struct World {
        var prepared: Set<String> = []
        var osBuild = "25A100"
        var selected = "whisper"
        var installed: Set<String> = ["whisper", "whisper-small-en", "parakeet-ultra", "apple"]
        var state = ModelPreparation()
        var log: [String] = []

        func ready(_ id: String) -> Bool {
            !ModelPreparation.slowFirstLoad(id) || prepared.contains(id)
        }

        var candidates: [ModelPreparation.Candidate] {
            SpeechModelCatalog.all.map { info in
                ModelPreparation.Candidate(
                    id: info.id, ready: ready(info.id), usable: installed.contains(info.id),
                    captureSampleRate: info.kind == .qwen3asr ? 24000 : 16000, readsSamples: info.kind != .apple)
            }
        }

        mutating func apply(_ step: Step) {
            switch step {
            case .relaunch(let build):
                if build != osBuild { prepared = [] }
                osBuild = build
                state = ModelPreparation()
            case .select(let id):
                selected = id
            case .idle:
                guard state.shouldPrepare(selected, ready: ready(selected)) else { return }
                state.start(selected)
                log.append("prepare \(selected)")
            case .loaded(let id):
                prepared.insert(id)
                state.finish(id, succeeded: true)
            case .failed(let id):
                state.finish(id, succeeded: false)
            case .removed(let id):
                prepared.remove(id)
                installed.remove(id)
            case .commit:
                let engine = state.engine(
                    forTakeOn: selected, ready: ready(selected), captureSampleRate: 16000, candidates: candidates)
                log.append("take \(engine)")
            }
        }
    }

    static let preparedWhisper: Set<String> = ["whisper"]

    static let orderings: [(String, Set<String>, [Step], [String])] = [
        ("prepared on this build: no preparation, the take uses it",
         preparedWhisper, [.idle, .commit], ["take whisper"]),
        ("first launch: a take before the preparation starts falls back",
         [], [.commit, .idle, .commit], ["take parakeet-ultra", "prepare whisper", "take parakeet-ultra"]),
        ("a take after the preparation finished uses the model",
         [], [.idle, .loaded("whisper"), .commit, .idle], ["prepare whisper", "take whisper"]),
        ("a failed preparation is not retried and the take waits for the model",
         [], [.idle, .failed("whisper"), .idle, .commit], ["prepare whisper", "take whisper"]),
        ("after an OS update the record no longer counts",
         preparedWhisper, [.relaunch(osBuild: "25B200"), .commit, .idle, .commit, .loaded("whisper"), .commit],
         ["take parakeet-ultra", "prepare whisper", "take parakeet-ultra", "take whisper"]),
        ("a relaunch after a failure prepares again",
         [], [.idle, .failed("whisper"), .relaunch(osBuild: "25A100"), .idle], ["prepare whisper", "prepare whisper"]),
        ("switching away during the preparation: the new model runs, the finished preparation still counts",
         [], [.idle, .select("parakeet-ultra"), .commit, .loaded("whisper"), .select("whisper"), .idle, .commit],
         ["prepare whisper", "take parakeet-ultra", "take whisper"]),
        ("switching to another slow model waits for the running preparation",
         [], [.idle, .select("whisper-small-en"), .idle, .commit, .loaded("whisper"), .idle, .commit,
                .loaded("whisper-small-en"), .commit],
         ["prepare whisper", "take parakeet-ultra", "prepare whisper-small-en", "take whisper",
          "take whisper-small-en"]),
        ("a prepared slow model can stand in for another",
         [], [.select("whisper-small-en"), .idle, .loaded("whisper-small-en"), .removed("parakeet-ultra"),
               .select("whisper"), .commit],
         ["prepare whisper-small-en", "take whisper-small-en"]),
        ("the model removed during its preparation needs preparing again",
         [], [.idle, .loaded("whisper"), .removed("whisper"), .idle],
         ["prepare whisper", "prepare whisper"]),
        ("with no other installed model the take falls back to Apple",
         [], [.removed("parakeet-ultra"), .removed("whisper-small-en"), .idle, .commit],
         ["prepare whisper", "take apple"]),
        ("with nothing to fall back to the take waits for the model",
         [], [.removed("parakeet-ultra"), .removed("whisper-small-en"), .removed("apple"), .idle, .commit],
         ["prepare whisper", "take whisper"]),
    ]

    @Test(arguments: orderings.indices)
    func eventOrderings(_ index: Int) {
        let (name, prepared, steps, expected) = Self.orderings[index]
        var world = World()
        world.prepared = prepared
        for step in steps { world.apply(step) }
        #expect(world.log == expected, "\(name)")
    }

    @Test func theFallbackMustTakeTheCapturedAudio() {
        func candidate(_ id: String, rate: Int, samples: Bool = true, usable: Bool = true) -> ModelPreparation.Candidate {
            .init(id: id, ready: true, usable: usable, captureSampleRate: rate, readsSamples: samples)
        }
        let state = ModelPreparation()
        func take(_ candidates: [ModelPreparation.Candidate]) -> String {
            state.engine(forTakeOn: "whisper", ready: false, captureSampleRate: 16000, candidates: candidates)
        }
        #expect(take([candidate("qwen3-asr-1.7b", rate: 24000)]) == "whisper")
        #expect(take([candidate("qwen3-asr-1.7b", rate: 24000), candidate("parakeet", rate: 16000)]) == "parakeet")
        #expect(take([candidate("apple", rate: 24000, samples: false)]) == "apple")
        #expect(take([candidate("parakeet", rate: 16000, usable: false)]) == "whisper")
        #expect(take([candidate("whisper", rate: 16000)]) == "whisper")
        #expect(take([candidate("apple", rate: 16000, samples: false), candidate("parakeet", rate: 16000),
                      candidate("parakeet-ultra", rate: 16000)]) == "parakeet-ultra")
        let unprepared = ModelPreparation.Candidate(
            id: "whisper-small-en", ready: false, usable: true, captureSampleRate: 16000, readsSamples: true)
        #expect(take([unprepared]) == "whisper")
    }
}
