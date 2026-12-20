import Foundation
import Testing
@testable import KeyScribeKit

struct CloudSpeechTests {
    @Test func cloudListNormalizesOnRead() throws {
        let toml = """
        schema_version = 1
        [stt]
        cloud_models = [{connection = "a", model = "first"}, {connection = "a", model = "second"}, {connection = "b", model = "old"}]
        [stt.cloud]
        connection = "b"
        model = "current"
        """
        let settings = try SettingsStore.decode(from: toml)
        #expect(settings.stt.cloudModels == [.init(connection: "a", model: "first"), .init(connection: "b", model: "current")])
        #expect(SettingsStore.unknownKeys(in: toml).isEmpty)
        #expect(try SettingsStore.decode(from: SettingsStore.encode(settings)) == settings)
        #expect(try !SettingsStore.encode(Settings.defaults).contains("cloud_models"))
    }

    @Test func cloudOperations() {
        let a = CloudSpeechChoice(connection: "a", model: "one")
        let b = CloudSpeechChoice(connection: "b", model: "two")
        let updated = CloudSpeechChoice(connection: "a", model: "three")
        let initial = Settings.STT(engine: "local", eviction: .balanced, cloud: a, cloudModels: [a, b])
        let cases: [((inout Settings.STT) -> Void, String, CloudSpeechChoice?, [CloudSpeechChoice])] = [
            ({ $0.saveCloudModel(updated) }, "local", updated, [updated, b]),
            ({ $0.saveCloudModel(.init(connection: "c", model: "new")) }, "local", a, [a, b, .init(connection: "c", model: "new")]),
            ({ $0.removeCloudModel(connection: "a") }, "local", nil, [b]),
            ({ $0.connectionDeleted("b") }, "local", a, [a]),
            ({ $0.connectionDeleted("a") }, "local", nil, [b]),
            ({ $0.useCloudModel(connection: "b") }, "local", b, [a, b]),
            ({ $0.useOnThisMac() }, "local", nil, [a, b]),
            ({ $0.useLocalModel("other") }, "other", nil, [a, b]),
            ({ $0.setBackup("other") }, "other", a, [a, b])
        ]
        for (operation, engine, cloud, list) in cases {
            var stt = initial
            operation(&stt)
            #expect(stt.engine == engine)
            #expect(stt.cloud == cloud)
            #expect(stt.cloudModels == list)
        }
    }

    @Test func qualificationVerdictAndCopy() {
        let outcomes: [CloudSpeechTest.ClipResult] = [.text("words"), .text(" \n"), .failed("Upload failed.")]
        let reasons: [[String?]] = [
            ["This model invents words on silence.", nil, "Upload failed."],
            ["No text came back for the speech clip.", "No text came back for the speech clip.", "Upload failed."],
            ["Upload failed.", "Upload failed.", "Upload failed."]
        ]
        for (i, speech) in outcomes.enumerated() {
            for (j, silence) in outcomes.enumerated() {
                #expect(CloudSpeechTest.failure(speech: speech, silence: silence) == reasons[i][j])
            }
        }
        #expect(CloudSpeechCopy.name(connection: "Gemini", model: "speech") == "Gemini · speech")
        #expect(CloudSpeechCopy.cloudModel(connection: "Gemini", model: "speech") == "Gemini · speech (cloud)")
        #expect(CloudSpeechCopy.status(connection: "Gemini") == "Gemini (cloud)")
        #expect(CloudSpeechCopy.localModel("Apple Speech") == "Apple Speech (on this Mac)")
    }

    @Test func speechCopyNamesTheServiceTheVoiceGoesTo() {
        #expect(CloudSpeechCopy.everyMode(connection: "Gemini") == "Speech: Gemini (cloud), every mode")
        #expect(CloudSpeechCopy.modeFact(connection: "Gemini") == "Your voice is sent to Gemini to transcribe")
        #expect(CloudSpeechCopy.redactionNote == "This hides text only; your voice is sent as audio.")
        #expect(CloudSpeechCopy.keptOutOfHistory(connection: "Gemini")
            == "Your voice still goes to Gemini, so the HUD is then the only record of where it went.")
    }

    @Test(arguments: [(false, nil), (true, nil), (false, "Gemini"), (true, "Gemini")] as [(Bool, String?)])
    func historyAndRedactionCaptionsMentionTheVoiceOnlyWhileItGoesToTheCloud(excluded: Bool, connection: String?) {
        let history = CloudSpeechCopy.historyHelp("Never written.", excluded: excluded, connection: connection)
        #expect(history == (excluded && connection != nil
            ? "Never written. Your voice still goes to Gemini, so the HUD is then the only record of where it went."
            : "Never written."))
        let redaction = CloudSpeechCopy.redactionHelp("Hides text.", connection: connection)
        #expect(redaction == (connection != nil ? "Hides text. This hides text only; your voice is sent as audio." : "Hides text."))
    }

    @Test(arguments: [
        ("gemini-2.5-flash", nil, "Gemini · gemini-2.5-flash"),
        ("", "gemini-transcribe-1", "Speech: gemini-transcribe-1\nRewrite: not set"),
        ("  ", "gemini-transcribe-1", "Speech: gemini-transcribe-1\nRewrite: not set"),
        ("gemini-2.5-flash", "gemini-transcribe-1", "Speech: gemini-transcribe-1\nRewrite: gemini-2.5-flash"),
    ] as [(String, String?, String)])
    func serviceSummaryListsSpeechBesideRewrite(rewrite: String, speech: String?, summary: String) {
        #expect(CloudSpeechCopy.serviceSummary(service: "Gemini", rewriteModel: rewrite, speechModel: speech) == summary)
    }

    @Test func cloudChoiceRoundTripsAlongsideTheLocalEngine() throws {
        let toml = """
        schema_version = 1
        [stt]
        engine = "local-model"
        [stt.cloud]
        connection = "speech-service"
        model = "gpt-transcribe"
        """
        let settings = try SettingsStore.decode(from: toml)
        #expect(settings.schemaVersion == 1)
        #expect(settings.stt.engine == "local-model")
        #expect(settings.stt.cloud == CloudSpeechChoice(connection: "speech-service", model: "gpt-transcribe"))
        #expect(SettingsStore.unknownKeys(in: toml).isEmpty)
        #expect(SettingsStore.unknownKeys(in: toml + "\nextra = true").map(\.path) == ["stt.cloud.extra"])
        let encoded = try SettingsStore.encode(settings)
        #expect(encoded.contains("[stt.cloud]"))
        #expect(try SettingsStore.decode(from: encoded) == settings)
        #expect(try SettingsStore.decode(from: "schema_version = 1").stt.cloud == nil)
        #expect(Settings.defaults.stt.cloud == nil)
        #expect(try !SettingsStore.encode(Settings.defaults).contains("[stt.cloud]"))
    }

    @Test(arguments: ["connection = \"speech-service\"", "model = \"gpt-transcribe\"", ""])
    func aPartialCloudChoiceDoesNotDiscardTheRestOfSettings(_ field: String) throws {
        let settings = try SettingsStore.decode(from: """
        schema_version = 1
        [stt]
        engine = "local-model"
        [stt.cloud]
        \(field)
        """)
        #expect(settings.stt.engine == "local-model")
        #expect(settings.stt.cloud?.connection == (field.hasPrefix("connection") ? "speech-service" : ""))
        #expect(settings.stt.cloud?.model == (field.hasPrefix("model") ? "gpt-transcribe" : ""))
    }

    @Test func cloudFlagDefaultsOffPersistsAndElidesOffWithAVisibleToggle() throws {
        var settings = Settings.defaults
        #expect(!settings.features.isEnabled(.cloudTranscription))
        #expect(Feature.allCases.contains(.cloudTranscription))
        settings.features.setEnabled(true, for: .cloudTranscription)
        let toml = try SettingsStore.encode(settings)
        #expect(toml.contains("cloud_transcription = true"))
        settings = try SettingsStore.decode(from: toml)
        #expect(settings.features.isEnabled(.cloudTranscription))
        settings.features.setEnabled(false, for: .cloudTranscription)
        #expect(try !SettingsStore.encode(settings).contains("cloud_transcription"))
    }

    @Test func providersExposeOnlyTestedOrValidTypedSpeechModels() {
        let cases: [(Connection.Provider, CloudSpeechShape?, [String]?)] = [
            (.openai, .openAITranscriptions, ["gpt-transcribe"]),
            (.openaiCompatible, .openAITranscriptions, nil),
            (.gemini, .geminiInteractions, ["gemini-transcribe-1"]),
            (.anthropic, nil, []),
        ]
        for (provider, shape, offered) in cases {
            #expect(CloudSpeechModels.shape(for: provider) == shape)
            #expect(CloudSpeechModels.offered(for: provider) == offered)
            for model in offered ?? ["custom/speech"] {
                #expect(CloudSpeechModels.isOffered("  \(model)\n", for: provider))
            }
            #expect(!CloudSpeechModels.isOffered(" \n", for: provider))
            #expect(!CloudSpeechModels.isOffered("a\nb", for: provider))
        }
        #expect(!CloudSpeechModels.isOffered("gpt-4o-transcribe", for: .openai))
        #expect(!CloudSpeechModels.isOffered("gemini-2.5-flash", for: .gemini))
        #expect(!CloudSpeechModels.isOffered("gpt-transcribe", for: .anthropic))
    }

    @Test func speechConfigurationSharesChecksButIgnoresTheRewriteModel() {
        var service = connection(.openaiCompatible)
        service.authMethod = .tokenCommand
        #expect(service.speechConfigIssue(permits: { _ in false }) == .notPermitted)
        #expect(service.speechConfigIssue(permits: { _ in true }) == .missingBaseURL)
        #expect(service.configIssue == .missingModel)
        service.baseUrl = "invalid"
        #expect(service.speechConfigIssue(permits: { _ in true }) == .invalidBaseURL)
        service.baseUrl = "https://example.com/v1"
        #expect(service.speechConfigIssue(permits: { _ in true }) == .missingTokenCommand)
        service.tokenCommand = "a\nb"
        #expect(service.speechConfigIssue(permits: { _ in true }) == .invalidTokenCommand)
        service.tokenCommand = "command"
        service.model = "invalid\nrewrite"
        #expect(service.speechConfigIssue(permits: { _ in true }) == nil)
        #expect(service.configIssue == .invalidModel)
    }

    @Test func endpointsFollowEachSpeechShape() {
        let cases: [(Connection.Provider, String?, String?)] = [
            (.openai, nil, "https://api.openai.com/v1/audio/transcriptions"),
            (.openai, " https://example.com/v1/ ", "https://example.com/v1/audio/transcriptions"),
            (.openaiCompatible, " https://example.com/speech// ", "https://example.com/speech/audio/transcriptions"),
            (.openaiCompatible, " ", nil),
            (.openaiCompatible, "invalid", nil),
            (.gemini, "https://example.com", "https://generativelanguage.googleapis.com/v1beta/interactions"),
            (.anthropic, nil, nil),
        ]
        for (provider, base, expected) in cases {
            #expect(CloudSpeechRequest.endpoint(for: connection(provider, base))?.absoluteString == expected)
        }
    }

    @Test func openAIRequestMatchesTheMeasuredMultipartWireFormat() {
        let wav = Data([0, 255, 13, 10])
        let request = CloudSpeechRequest.body(shape: .openAITranscriptions, model: "gpt-transcribe", wav: wav, boundary: "test")
        let header = [
            "--test", "Content-Disposition: form-data; name=\"model\"", "", "gpt-transcribe",
            "--test", "Content-Disposition: form-data; name=\"response_format\"", "", "json",
            "--test", "Content-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"",
            "Content-Type: audio/wav", "", "",
        ].joined(separator: "\r\n")
        #expect(request.contentType == "multipart/form-data; boundary=test")
        #expect(request.body == Data(header.utf8) + wav + Data("\r\n--test--\r\n".utf8))
    }

    @Test func geminiRequestIncludesInlineWAVAndDisablesStorage() throws {
        let request = CloudSpeechRequest.body(shape: .geminiInteractions, model: "gemini-transcribe-1", wav: Data([0, 255]), boundary: "unused")
        #expect(request.contentType == "application/json")
        let json = try #require(JSONSerialization.jsonObject(with: request.body) as? NSDictionary)
        #expect(json == [
            "model": "gemini-transcribe-1", "store": false,
            "input": [["type": "audio", "mime_type": "audio/wav", "data": "AP8="]],
        ] as NSDictionary)
    }

    @Test func transcriptsReadProviderTextInOrder() throws {
        let cases: [(CloudSpeechShape, String, String)] = [
            (.openAITranscriptions, #"{"text":"Hello."}"#, "Hello."),
            (.openAITranscriptions, #"{"text":""}"#, ""),
            (.geminiInteractions, #"{"status":"completed","output_text":"direct","outputs":[{"type":"text","text":"ignored"}]}"#, "direct"),
            (.geminiInteractions, #"{"status":"completed","output_text":"","outputs":[{"content":[{"type":"text","text":"one"},{"type":"text","text":" two"}]}],"steps":[{"type":"text","text":"ignored"}]}"#, "one two"),
            (.geminiInteractions, #"{"status":"completed","outputs":[{"type":"thought","text":"ignored"}],"steps":[{"type":"text","text":"fallback"}]}"#, "fallback"),
            (.geminiInteractions, #"{"status":"completed"}"#, ""),
        ]
        for (shape, json, expected) in cases {
            #expect(try CloudSpeechRequest.transcript(shape: shape, from: Data(json.utf8)) == expected)
        }
    }

    @Test func malformedAndIncompleteRepliesThrowOnlyBodyFreeErrors() {
        let cases: [(CloudSpeechShape, String)] = [
            (.openAITranscriptions, "body-marker"),
            (.openAITranscriptions, #"{"error":"body-marker"}"#),
            (.openAITranscriptions, #"{"text":42,"error":"body-marker"}"#),
            (.geminiInteractions, #"{"status":"running","output_text":"body-marker"}"#),
            (.geminiInteractions, #"{"status":"completed","output_text":42,"error":"body-marker"}"#),
        ]
        for (shape, json) in cases {
            #expect(throws: CloudSpeechRequest.ReplyError.self) {
                try CloudSpeechRequest.transcript(shape: shape, from: Data(json.utf8))
            }
        }
    }

    @Test func sizeCapsAccountForWAVAndBase64WithHeadroom() {
        let headroom = 64 * 1024
        let openAIBytes = 25 * 1024 * 1024 - headroom
        let geminiBytes = 20_000_000 - headroom
        let openAISeconds = Double(openAIBytes) / 32_000
        let geminiSeconds = Double(geminiBytes) * 3 / 4 / 32_000
        #expect(CloudSpeechRequest.maxAudioSeconds(shape: .openAITranscriptions, sampleRate: 16_000) == openAISeconds)
        #expect(CloudSpeechRequest.maxAudioSeconds(shape: .geminiInteractions, sampleRate: 16_000) == geminiSeconds)
    }

    @Test func wavEncodingWritesTheHeaderAndClippedLittleEndianSamples() {
        let wav = WAVEncoding.pcm16([-2, -0.5, 0, 0.5, 2], sampleRate: 16_000)
        #expect(Array(wav) == [
            82, 73, 70, 70, 46, 0, 0, 0, 87, 65, 86, 69,
            102, 109, 116, 32, 16, 0, 0, 0, 1, 0, 1, 0,
            128, 62, 0, 0, 0, 125, 0, 0, 2, 0, 16, 0,
            100, 97, 116, 97, 10, 0, 0, 0,
            1, 128, 0, 192, 0, 0, 0, 64, 255, 127,
        ])
    }

    private func connection(_ provider: Connection.Provider, _ base: String? = nil) -> Connection {
        Connection(id: "speech-service", name: "Speech service", provider: provider, model: "", keyRef: "", baseUrl: base)
    }
}
