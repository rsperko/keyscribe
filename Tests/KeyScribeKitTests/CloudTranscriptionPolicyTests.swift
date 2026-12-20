import Testing
@testable import KeyScribeKit

struct CloudTranscriptionPolicyTests {
    private typealias Policy = CloudTranscriptionPolicy

    @Test(arguments: Policy.Refusal.allCases) func everyRefusalHasAReason(_ refusal: CloudTranscriptionPolicy.Refusal) {
        #expect(!DataBoundary.speechRefusalReason(refusal, service: "Speech service").isEmpty)
    }

    @Test func everyRefusalIsCheckedIndependentlyAndInOrder() {
        let allowed = Policy.Facts(
            available: true,
            connection: Connection(id: "speech", name: "Speech", provider: .openai, model: "", keyRef: ""),
            model: "gpt-transcribe", permits: true, passwordFieldAtPress: false, passwordFieldAtRelease: false,
            speechConfirmed: true, audioSeconds: 5, sampleRate: 16_000, online: true, realTake: true, credentialReady: true)
        let cases: [(Policy.Refusal, (inout Policy.Facts) -> Void)] = [
            (.unavailable, { $0.available = false }),
            (.noConnection, { $0.connection = nil }),
            (.notPermitted, { $0.permits = false }),
            (.connectionIssue, { $0.connection?.provider = .anthropic }),
            (.connectionIssue, { $0.connection?.provider = .openaiCompatible }),
            (.modelNotOffered, { $0.model = "unlisted" }),
            (.passwordField, { $0.passwordFieldAtPress = true }),
            (.passwordField, { $0.passwordFieldAtRelease = true }),
            (.speechNotConfirmed, { $0.speechConfirmed = false }),
            (.tooLong, { $0.audioSeconds = nil }),
            (.tooLong, { $0.audioSeconds = 1_000 }),
            (.offline, { $0.online = false }),
            (.notARealTake, { $0.realTake = false }),
            (.noCredential, { $0.credentialReady = false }),
        ]
        #expect(Set(cases.map(\.0)) == Set(Policy.Refusal.allCases))
        #expect(Policy.refusal(allowed) == nil)
        for (index, row) in cases.enumerated() {
            let (expected, change) = row
            var facts = allowed
            change(&facts)
            #expect(Policy.refusal(facts) == expected)
            for (_, laterChange) in cases.dropFirst(index + 1) {
                var combined = facts
                laterChange(&combined)
                #expect(Policy.refusal(combined) == expected)
            }
        }
    }
}
