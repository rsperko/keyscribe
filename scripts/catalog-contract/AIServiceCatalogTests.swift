import Testing
@testable import KeyScribeKit

// Replaces the public-lineup tests in the swapped copy. It also proves the swap took effect: without it a
// broken swap would run the permissive public catalog and pass vacuously.
struct AIServiceCatalogTests {
    @Test func lineupIsTheStandInProxyOfferedTwice() {
        #expect(AIServiceCatalog.all.map(\.id) == ["proxy", "proxy-open"])
        #expect(AIServiceCatalog.defaultPreset.allowedAuthMethods == [.tokenCommand])
    }

    @Test func noPresetOffersAnAPIKey() {
        for preset in AIServiceCatalog.all + [AIServiceCatalog.custom] {
            #expect(!preset.allowedAuthMethods.contains(.apiKey))
        }
    }

    @Test func permitsOnlyTheProxyEndpoint() {
        #expect(AIServiceCatalog.permits(Connection(
            id: "c", name: "c", provider: .openaiCompatible, model: "m", keyRef: "k",
            baseUrl: "https://PROXY.example.com/v1/")))
        #expect(!AIServiceCatalog.permits(Connection(
            id: "c", name: "c", provider: .openaiCompatible, model: "m", keyRef: "k",
            baseUrl: "https://elsewhere.example.com/v1")))
        #expect(!AIServiceCatalog.permits(Connection(
            id: "c", name: "c", provider: .gemini, model: "m", keyRef: "k")))
    }

    @Test(arguments: [
        Connection(id: "g", name: "g", provider: .gemini, model: "", keyRef: "k"),
        Connection(id: "o", name: "o", provider: .openai, model: "", keyRef: "k"),
        Connection(id: "w", name: "w", provider: .openaiCompatible, model: "", keyRef: "k",
                   baseUrl: "http://whisper.local:8000/v1"),
    ])
    func refusesCloudSpeechOffTheProxyOrigin(_ connection: Connection) {
        let model = CloudSpeechModels.offered(for: connection.provider)?.first ?? "whisper-1"
        let facts = CloudTranscriptionPolicy.Facts(
            available: true, connection: connection, model: model, permits: AIServiceCatalog.permits(connection),
            passwordFieldAtPress: false, passwordFieldAtRelease: false, speechConfirmed: true,
            audioSeconds: 2, sampleRate: 16_000, online: true, realTake: true, credentialReady: true)
        #expect(CloudTranscriptionPolicy.refusal(facts) == .notPermitted)
        #expect(connection.speechConfigIssue(permits: AIServiceCatalog.permits) == .notPermitted)
    }
}
