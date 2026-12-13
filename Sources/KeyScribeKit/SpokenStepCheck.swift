import Foundation

public struct SpokenStepCheck: Sendable, Hashable {
    public enum Outcome: Int, Sendable, Hashable, Comparable, CaseIterable {
        case notNeeded, fixedByReread, fixedByRerun, fellBack

        public static func < (lhs: Outcome, rhs: Outcome) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Step: Sendable, Hashable, CaseIterable { case postAlbert, alignment }
    public enum Output: Sendable, Hashable, CaseIterable { case d, tEn, en, asr }
    public enum Shape: Sendable, Hashable, CaseIterable { case a, b, firstOutputOnly }

    public let outcome: Outcome
    public let step: Step?
    public let outputs: Set<Output>
    public let shape: Shape?
    public let zeroShare: Double

    public init(outcome: Outcome, step: Step?, outputs: Set<Output>, shape: Shape?, zeroShare: Double) {
        self.outcome = outcome
        self.step = step
        self.outputs = outputs
        self.shape = shape
        self.zeroShare = zeroShare
    }

    public static func mostSevere(_ checks: [SpokenStepCheck]) -> SpokenStepCheck? {
        guard let worst = checks.map(\.outcome).max() else { return nil }
        return checks.first { $0.outcome == worst }
    }

    public var reportLine: String {
        let share = String(format: "%.4f", zeroShare)
        guard outcome != .notNeeded, let step else { return "Empty step result check: not needed, highest zero share \(share)" }
        let names = Output.allCases.filter(outputs.contains).map(\.name).joined(separator: " and ")
        return "Empty step result check: \(outcome.name), \(step.name) \(names) empty\(shape.map { " (\($0.name))" } ?? ""), zero share \(share)"
    }
}

private extension SpokenStepCheck.Outcome {
    var name: String {
        switch self {
        case .notNeeded: "not needed"
        case .fixedByReread: "fixed by re-read"
        case .fixedByRerun: "fixed by rerun"
        case .fellBack: "fell back to the macOS voice"
        }
    }
}

private extension SpokenStepCheck.Step {
    var name: String {
        switch self {
        case .postAlbert: "postAlbert"
        case .alignment: "alignment"
        }
    }
}

private extension SpokenStepCheck.Output {
    var name: String {
        switch self {
        case .d: "d"
        case .tEn: "t_en"
        case .en: "en"
        case .asr: "asr"
        }
    }
}

private extension SpokenStepCheck.Shape {
    var name: String {
        switch self {
        case .a: "shape A"
        case .b: "shape B"
        case .firstOutputOnly: "first output only"
        }
    }
}
