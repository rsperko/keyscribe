import Testing
@testable import KeyScribeKit

struct ModelMaintenanceTests {
    private let known = ["parakeet", "parakeet-tdt-ctc-110m", "whisper"]
    private let owned: [String: [String]] = [
        "parakeet": ["parakeet-tdt-0.6b-v3", "parakeet-ctc-0.6b-coreml"],
        "parakeet-tdt-ctc-110m": ["parakeet-tdt-ctc-110m", "parakeet-ctc-110m-coreml"],
        "whisper": ["whisper"],
    ]

    @Test func keepsCompleteModelAndItsDirs() {
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: ["parakeet"],
            dirsOnDisk: ["parakeet-tdt-0.6b-v3", "parakeet-ctc-0.6b-coreml"], keep: ["installed.json"])
        #expect(plan.installed == ["parakeet"])
        #expect(plan.removeDirs.isEmpty)
    }

    @Test func adoptsCompleteButUnmarkedModel() {
        // completeIds reflects disk reality regardless of the prior marker — a finished download that
        // never got recorded is adopted rather than deleted.
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: ["whisper"],
            dirsOnDisk: ["whisper"])
        #expect(plan.installed == ["whisper"])
        #expect(plan.removeDirs.isEmpty)
    }

    @Test func dropsAndDeletesIncompleteModel() {
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: [],
            dirsOnDisk: ["parakeet-tdt-0.6b-v3"])
        #expect(plan.installed.isEmpty)
        #expect(plan.removeDirs == ["parakeet-tdt-0.6b-v3"])
    }

    @Test func preservesUnrecognizedDirs() {
        // The models dir is shared across build variants: a dir this binary doesn't recognize could be a
        // newer build's engine or the other variant's in-flight download, so only dirs owned by a
        // KNOWN-but-incomplete engine are removed.
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: ["parakeet"],
            dirsOnDisk: ["parakeet-tdt-0.6b-v3", "parakeet-ctc-0.6b-coreml", "some-newer-engine"])
        #expect(plan.removeDirs.isEmpty)
    }

    @Test func protectsRecentlyModifiedDirOfIncompleteEngine() {
        // A partial dir is normally removed, but not while actively written — the other variant may be
        // mid-download into the shared dir.
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: [],
            dirsOnDisk: ["parakeet-tdt-0.6b-v3"], protectedDirs: ["parakeet-tdt-0.6b-v3"])
        #expect(plan.removeDirs.isEmpty)
    }

    @Test func preservesUnknownMarkerIds() {
        // installed.json is shared: an id this binary doesn't know belongs to the other variant or a
        // newer build, so it must survive the marker rewrite rather than being clobbered.
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: ["parakeet"],
            dirsOnDisk: ["parakeet-tdt-0.6b-v3", "parakeet-ctc-0.6b-coreml"],
            markedIds: ["parakeet", "future-engine"])
        #expect(plan.installed == ["parakeet", "future-engine"])
    }

    @Test func dropsRetiredMarkerIdsButKeepsOtherUnknownIds() {
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: ["parakeet"],
            dirsOnDisk: ["parakeet-tdt-0.6b-v3", "parakeet-ctc-0.6b-coreml"],
            markedIds: ["parakeet", "retired-engine", "future-engine"], retiredIds: ["retired-engine"])
        #expect(plan.installed == ["parakeet", "future-engine"])
    }

    @Test func keepsPartialSecondaryDirOfInstalledEngine() {
        // reconcile only removes owned dirs of a known-but-incomplete engine, so a secondary dir of an
        // installed (complete) engine survives even if partial.
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: ["parakeet"],
            dirsOnDisk: ["parakeet-tdt-0.6b-v3", "parakeet-ctc-0.6b-coreml"])
        #expect(plan.removeDirs.isEmpty)
    }

    @Test func protectsKeepEntries() {
        let plan = ModelMaintenance.reconcile(
            knownIds: known, owned: owned, completeIds: [],
            dirsOnDisk: ["installed.json"], keep: ["installed.json"])
        #expect(plan.removeDirs.isEmpty)
    }

    struct Awaiting: Sendable {
        let selected: String?
        let dirs: Set<String>
        let complete: Set<String>
        let expected: Set<String>
    }

    @Test(arguments: [
        Awaiting(selected: "whisper", dirs: ["whisper"], complete: [], expected: ["whisper"]),
        Awaiting(selected: nil, dirs: ["whisper"], complete: [], expected: []),
        Awaiting(selected: "parakeet", dirs: ["whisper"], complete: [], expected: []),
        Awaiting(selected: "whisper", dirs: [], complete: [], expected: []),
        Awaiting(selected: "whisper", dirs: ["whisper", "whisper-large-v3"], complete: ["whisper"], expected: []),
    ])
    func onlyTheSelectedModelWhoseOlderInstallIsStillOnDiskAwaitsItsReinstall(_ row: Awaiting) {
        let awaiting = ModelMaintenance.awaitingReinstall(
            catalog: SpeechModelCatalog.all, completeIds: row.complete, dirsOnDisk: row.dirs, selectedId: row.selected)
        #expect(awaiting == row.expected)
    }

    struct Superseded: Sendable {
        let marked: Set<String>
        let complete: Set<String>
        let awaiting: Set<String>
        let expected: Set<String>
    }

    @Test(arguments: [
        Superseded(marked: ["whisper"], complete: [], awaiting: [], expected: ["whisper"]),
        Superseded(marked: [], complete: ["whisper"], awaiting: [], expected: ["whisper"]),
        Superseded(marked: ["whisper"], complete: [], awaiting: ["whisper"], expected: []),
        Superseded(marked: [], complete: [], awaiting: [], expected: []),
    ])
    func anOlderInstallIsRemovedUnlessItsModelAwaitsItsReinstall(_ row: Superseded) {
        let removed = ModelMaintenance.supersededDirsToRemove(
            catalog: SpeechModelCatalog.all, completeIds: row.complete, markedIds: row.marked, awaitingIds: row.awaiting,
            dirsOnDisk: ["whisper", "whisper-large-v3"], ownedDirs: ["whisper-large-v3"])
        #expect(removed == row.expected)
    }

    @Test func onlyStandardWhisperNamesAnOlderInstall() {
        let superseded = SpeechModelCatalog.all.filter { !$0.supersededInstallDirs.isEmpty }
        #expect(superseded.map(\.id) == ["whisper"])
        #expect(superseded.first?.supersededInstallDirs == ["whisper"])
    }
}
