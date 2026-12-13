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
    public let zeroShare: Double

    public init(outcome: Outcome, step: Step?, outputs: Set<Output>, zeroShare: Double) {
        self.outcome = outcome
        self.step = step
        self.outputs = outputs
        self.zeroShare = zeroShare
    }

    public var shape: Shape? {
        guard let step, !outputs.isEmpty else { return nil }
        switch (outputs.contains(step.outputs[0]), outputs.contains(step.outputs[1])) {
        case (true, true): return .a
        case (false, true): return .b
        default: return .firstOutputOnly
        }
    }

    public static func combined(_ checks: [SpokenStepCheck]) -> SpokenStepCheck? {
        guard let worst = checks.map(\.outcome).max() else { return nil }
        guard worst == .notNeeded else { return checks.first { $0.outcome == worst } }
        return SpokenStepCheck(outcome: .notNeeded, step: nil, outputs: [], zeroShare: checks.map(\.zeroShare).max() ?? 0)
    }

    public var detail: String {
        let share = String(format: "%.4f", zeroShare)
        guard let step else { return "highest zero share \(share)" }
        let names = Output.allCases.filter(outputs.contains).map(\.name).joined(separator: " and ")
        return "\(step.name) \(names) empty\(shape.map { " (\($0.name))" } ?? ""), zero share \(share)"
    }

    public var reportLine: String { "Empty step result check: \(outcome.name), \(detail)" }
}

public extension SpokenStepCheck.Step {
    var outputs: [SpokenStepCheck.Output] {
        switch self {
        case .postAlbert: [.d, .tEn]
        case .alignment: [.en, .asr]
        }
    }
}

private extension SpokenStepCheck.Outcome {
    var name: String {
        switch self {
        case .notNeeded: "not needed"
        case .fixedByReread: "fixed by re-read"
        case .fixedByRerun: "fixed by rerun"
        case .fellBack: "fell back, still empty after a rerun"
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
