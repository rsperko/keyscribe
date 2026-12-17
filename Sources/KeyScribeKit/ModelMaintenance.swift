import Foundation

// Pure reconciliation between the install marker (intent) and what is on disk (reality). The caller supplies
// which known engine ids have complete files; this decides the marker's new contents and which dirs are safe to
// delete. A complete-but-unmarked model is adopted (a download that finished right before a crash is recovered);
// a partial dir of a known-but-incomplete engine is an orphan to remove; dirs owned by a still-installed engine
// are always kept (including a partial bias model the SDK will self-heal on next load).
//
// The models dir is SHARED across build variants and app versions, so this binary is not the sole authority over
// it. It therefore never touches a dir it does not recognize (an id absent from `owned`), never deletes one the
// caller flags recently modified (`protectedDirs`, an active cross-variant download), and preserves marker ids it
// does not know (`markedIds`) so the rewrite unions rather than clobbers the other variant's bookkeeping. The one
// exception is `retiredIds`: models no build ships anymore, whose files the app deletes at launch.
public enum ModelMaintenance {
    public struct Plan: Equatable, Sendable {
        public let installed: Set<String>
        public let removeDirs: Set<String>

        public init(installed: Set<String>, removeDirs: Set<String>) {
            self.installed = installed
            self.removeDirs = removeDirs
        }
    }

    public static func reconcile(
        knownIds: [String],
        owned: [String: [String]],
        completeIds: Set<String>,
        dirsOnDisk: Set<String>,
        markedIds: Set<String> = [],
        retiredIds: Set<String> = [],
        protectedDirs: Set<String> = [],
        keep: Set<String> = []
    ) -> Plan {
        let complete = Set(knownIds.filter { completeIds.contains($0) })
        let installed = complete.union(markedIds.subtracting(knownIds).subtracting(retiredIds))

        let ownedByKnown = Set(knownIds.flatMap { owned[$0] ?? [] })
        let keepDirs = Set(complete.flatMap { owned[$0] ?? [] }).union(keep)
        let removeDirs = dirsOnDisk
            .intersection(ownedByKnown)
            .subtracting(keepDirs)
            .subtracting(protectedDirs)
        return Plan(installed: installed, removeDirs: removeDirs)
    }

    public static func awaitingReinstall(
        catalog: [SpeechModelInfo], completeIds: Set<String>, dirsOnDisk: Set<String>, selectedId: String?
    ) -> Set<String> {
        Set(catalog.filter { model in
            model.id == selectedId && !completeIds.contains(model.id)
                && !dirsOnDisk.isDisjoint(with: model.supersededInstallDirs)
        }.map(\.id))
    }

    public static func supersededDirsToRemove(
        catalog: [SpeechModelInfo], completeIds: Set<String>, markedIds: Set<String>, awaitingIds: Set<String>,
        dirsOnDisk: Set<String>, ownedDirs: Set<String>
    ) -> Set<String> {
        Set(catalog.filter { model in
            (completeIds.contains(model.id) || markedIds.contains(model.id)) && !awaitingIds.contains(model.id)
        }.flatMap(\.supersededInstallDirs)).intersection(dirsOnDisk).subtracting(ownedDirs)
    }
}
