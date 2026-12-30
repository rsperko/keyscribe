import Testing
@testable import KeyScribeApp

struct UnhurriedClipboard: SuiteTrait, TestTrait, TestScoping {
    static let limitSeconds = 30.0

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await TextInserter.PasteboardSnapshot.$readBudgetSeconds.withValue(Self.limitSeconds) {
            try await TextInserter.PasteboardSnapshot.$renderBudgetSeconds.withValue(Self.limitSeconds, operation: function)
        }
    }
}

extension Trait where Self == UnhurriedClipboard {
    static var unhurriedClipboard: Self { Self() }
}
