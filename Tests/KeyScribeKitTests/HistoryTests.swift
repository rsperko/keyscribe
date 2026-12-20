import Foundation
import Testing
@testable import KeyScribeKit

private func sampleEntry(
    heard: String = "send the report", result: String = "Send the report.",
        mode: String = "Polish", outcome: HistoryEntry.Outcome = .inserted,
    at seconds: TimeInterval = 0
) -> HistoryEntry {
    HistoryEntry(
        timestamp: Date(timeIntervalSince1970: 1_700_000_000 + seconds),
        modeName: mode, heard: heard, result: result, outcome: outcome,
        cloudInvolved: outcome != .inserted, redaction: false, contextCategories: [])
}

struct HistoryEntryCodecTests {
    @Test func roundTripsThroughJsonLine() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Email", heard: "polish that", result: "Polished.", outcome: .localFallback,
            cloudInvolved: true, redaction: true, contextCategories: ["app"],
            connection: "oMLX", model: "Qwen3-Coder-30B", prompt: "system\n⟦SN:REDACT:1⟧")
        let decoded = try HistoryEntry(jsonLine: try entry.jsonLine())
        #expect(decoded == entry)
    }

    @Test func speechAudioRoundTripsUnderItsOnDiskKey() throws {
        var entry = sampleEntry()
        entry.engine = "Local model"
        entry.speechAudio = .init(fate: .mayHaveBeenReceived, host: "api.example.com", seconds: 2.5, reason: "timed out",
            service: "Speech service", model: "speech-model", textFromCloud: false)
        let line = try entry.jsonLine()
        #expect(line.contains("\"speech_audio\":"))
        #expect(line.contains("\"fate\":\"may_have_been_received\""))
        #expect(try HistoryEntry(jsonLine: line) == entry)
    }

    @Test func supportFieldsRoundTripUnderTheirOnDiskKeys() throws {
        var entry = sampleEntry()
        entry.appVersion = "0.9.2 (812)"
        entry.osVersion = "Version 26.7.1 (Build 25H12)"
        entry.targetApp = "com.microsoft.VSCode"
        entry.deliveryAttempted = "clipboard (appChanged)"
        entry.stageMillis = ["transcribe": 90, "insert": 12]
        entry.audioSeconds = 2.5
        entry.error = "Paste did not land"
        entry.shortcutCandidates = [ModeCandidate(id: "ide", name: "IDE", verdict: .notAvailableHere)]
        let line = try entry.jsonLine()
        for key in ["app_version", "os_version", "target_app", "delivery_attempted", "stage_ms", "audio_seconds",
                    "error", "shortcut_candidates", "not_available_here"] {
            #expect(line.contains("\"\(key)\""), "\(key) missing from \(line)")
        }
        #expect(try HistoryEntry(jsonLine: line) == entry)
    }

    @Test func modeChoiceAndRoutedPhraseRoundTrip() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Email", heard: "send this as an email", result: "…", outcome: .inserted,
            cloudInvolved: true, redaction: false, contextCategories: [],
            modeChoice: .spokenPhrase, routedPhrase: "as an email")
        let decoded = try HistoryEntry(jsonLine: try entry.jsonLine())
        #expect(decoded.modeChoice == .spokenPhrase)
        #expect(decoded.routedPhrase == "as an email")
        #expect(decoded == entry)
    }

    @Test func olderLinesWithoutModeChoiceDecodeToNil() throws {
        let line = """
        {"cloud_involved":false,"context_categories":[],"heard":"hello","mode":"Plain","outcome":"inserted","redaction":false,"result":"hello","timestamp":"2023-11-14T22:13:20Z"}
        """
        let decoded = try HistoryEntry(jsonLine: line)
        #expect(decoded.modeChoice == nil)
        #expect(decoded.routedPhrase == nil)
        #expect(decoded.triggerKey == nil)
        #expect(decoded.speechAudio == nil)
        #expect(try !decoded.jsonLine().contains("\"speech_audio\""))
    }

    @Test func aVoiceCommandRoundTripsWithItsFailureReason() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Voice Commands", heard: "deploy staging", transformed: "deploy staging",
            result: "~/bin/deploy staging", outcome: .commandFailed,
            cloudInvolved: false, redaction: false, contextCategories: [],
            failureReason: "Deploy failed (exit 2): no such environment")
        let line = try entry.jsonLine()
        #expect(line.contains("\"outcome\":\"command_failed\""))
        #expect(line.contains("\"failure_reason\":\"Deploy failed (exit 2): no such environment\""))
        #expect(try HistoryEntry(jsonLine: line) == entry)
    }

    @Test func summaryFactsAndStepsRoundTripUnderTheirOnDiskKeys() throws {
        var entry = sampleEntry(heard: "open the back end", result: "")
        entry.summary = "Opened backend"
        entry.facts = [.init(label: "Command", value: "Open"), .init(label: "Recipient", value: "backend")]
        entry.steps = [.init(at: Date(timeIntervalSince1970: 1_700_000_001), text: "Queued for backend")]
        let line = try entry.jsonLine()
        #expect(line.contains("\"summary\":\"Opened backend\""))
        #expect(line.contains("\"facts\":[{\"label\":\"Command\",\"value\":\"Open\"}"))
        #expect(line.contains("\"steps\":[{\"at\":\"2023-11-14T22:13:21Z\",\"text\":\"Queued for backend\"}]"))
        #expect(try HistoryEntry(jsonLine: line) == entry)
    }

    @Test func keptLocalTextIsTheOutcomeAReasonOrASkip() {
        var skipped = sampleEntry(outcome: .failed)
        #expect(!skipped.keptLocalText)
        skipped.rewriteSkippedMs = 1200
        #expect(skipped.keptLocalText)
        var fellBack = sampleEntry(outcome: .failed)
        fellBack.fallbackReason = "HTTP 500"
        #expect(fellBack.keptLocalText)
        #expect(sampleEntry(outcome: .localFallback).keptLocalText)
    }

    @Test func olderLinesWithoutSummaryFactsOrStepsDecodeToNilAndWriteNone() throws {
        let entry = sampleEntry()
        let line = try entry.jsonLine()
        for key in ["summary", "facts", "steps"] { #expect(!line.contains("\"\(key)\"")) }
        let decoded = try HistoryEntry(jsonLine: line)
        #expect(decoded.summary == nil && decoded.facts == nil && decoded.steps == nil)
    }

    @Test func aVoiceCommandRoundTripsWithWhatItReported() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Voice Commands", heard: "tab inbox", transformed: "tab inbox",
            result: "~/bin/tab inbox", outcome: .command,
            cloudInvolved: false, redaction: false, contextCategories: [],
            reported: "Switched to Inbox")
        let line = try entry.jsonLine()
        #expect(line.contains("\"reported\":\"Switched to Inbox\""))
        #expect(try HistoryEntry(jsonLine: line) == entry)
    }

    @Test func onlyCommandOutcomesAreCommands() {
        #expect(HistoryEntry.Outcome.command.isCommand)
        #expect(HistoryEntry.Outcome.commandFailed.isCommand)
        #expect(HistoryEntry.Outcome.commandStarted.isCommand)
        #expect(!HistoryEntry.Outcome.inserted.isCommand)
        #expect(!HistoryEntry.Outcome.failed.isCommand)
    }

    @Test func triggerKeyRoundTrips() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Email", heard: "…", result: "…", outcome: .inserted,
            cloudInvolved: false, redaction: false, contextCategories: [],
            modeChoice: .triggerKey, triggerKey: "Right-⌥")
        let decoded = try HistoryEntry(jsonLine: try entry.jsonLine())
        #expect(decoded.modeChoice == .triggerKey)
        #expect(decoded.triggerKey == "Right-⌥")
        #expect(decoded == entry)
    }

    @Test func transformedStageRoundTrips() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Email", heard: "teh github repo", transformed: "the GitHub repo",
            result: "The GitHub repo.", outcome: .inserted,
            cloudInvolved: true, redaction: false, contextCategories: [])
        let decoded = try HistoryEntry(jsonLine: try entry.jsonLine())
        #expect(decoded.transformed == "the GitHub repo")
        #expect(decoded == entry)
    }

    @Test func olderLinesWithoutTransformedDecodeToNil() throws {
        let line = """
        {"cloud_involved":false,"context_categories":[],"heard":"hello","mode":"Plain","outcome":"inserted","redaction":false,"result":"hello","timestamp":"2023-11-14T22:13:20Z"}
        """
        let decoded = try HistoryEntry(jsonLine: line)
        #expect(decoded.transformed == nil)
    }

    @Test func receivedReplyRoundTrips() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Polish", heard: "alright trying this again", result: "Alright, trying this again.",
            outcome: .inserted, cloudInvolved: true, redaction: false, contextCategories: [],
            connection: "Mistral small latest", model: "mistral-small-latest",
            prompt: "system…", received: "<content>Alright, trying this again.</content>")
        let decoded = try HistoryEntry(jsonLine: try entry.jsonLine())
        #expect(decoded.received == "<content>Alright, trying this again.</content>")
        #expect(decoded == entry)
    }

    @Test func olderLinesWithoutReceivedDecodeToNil() throws {
        let line = """
        {"cloud_involved":true,"context_categories":[],"heard":"hello","mode":"Polish","outcome":"inserted","prompt":"p","redaction":false,"result":"Hello.","timestamp":"2023-11-14T22:13:20Z"}
        """
        #expect(try HistoryEntry(jsonLine: line).received == nil)
    }

    @Test func sttEngineRoundTrips() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Plain", engine: "Parakeet TDT v3", heard: "hello", result: "Hello.",
            outcome: .inserted, cloudInvolved: false, redaction: false, contextCategories: [])
        let decoded = try HistoryEntry(jsonLine: try entry.jsonLine())
        #expect(decoded.engine == "Parakeet TDT v3")
        #expect(decoded == entry)
    }

    @Test func olderLinesWithoutEngineDecodeToNil() throws {
        let line = """
        {"cloud_involved":false,"context_categories":[],"heard":"hello","mode":"Plain","outcome":"inserted","redaction":false,"result":"hello","timestamp":"2023-11-14T22:13:20Z"}
        """
        #expect(try HistoryEntry(jsonLine: line).engine == nil)
    }

    @Test func inputDeviceRoundTrips() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Plain", engine: "Parakeet TDT v3", device: "MacBook Pro Microphone",
            heard: "hello", result: "Hello.",
            outcome: .inserted, cloudInvolved: false, redaction: false, contextCategories: [])
        let decoded = try HistoryEntry(jsonLine: try entry.jsonLine())
        #expect(decoded.device == "MacBook Pro Microphone")
        #expect(decoded == entry)
    }

    @Test func olderLinesWithoutDeviceDecodeToNil() throws {
        let line = """
        {"cloud_involved":false,"context_categories":[],"engine":"Parakeet TDT v3","heard":"hello","mode":"Plain","outcome":"inserted","redaction":false,"result":"hello","timestamp":"2023-11-14T22:13:20Z"}
        """
        #expect(try HistoryEntry(jsonLine: line).device == nil)
    }

    @Test func aStopAtTheRecordingLimitRoundTrips() throws {
        let entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Plain", heard: "hello", result: "hello",
            outcome: .inserted, cloudInvolved: false, redaction: false, contextCategories: [],
            stoppedAtLimit: true)
        let line = try entry.jsonLine()
        #expect(line.contains("\"stopped_at_limit\":true"))
        #expect(try HistoryEntry(jsonLine: line) == entry)
    }

    @Test func aSkippedRewriteRoundTripsWithHowLongItRan() throws {
        var entry = HistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            modeName: "Cleanup", heard: "hello", result: "hello",
            outcome: .localFallback, cloudInvolved: true, redaction: false, contextCategories: [])
        entry.rewriteSkippedMs = 17_460
        let line = try entry.jsonLine()
        #expect(line.contains("\"rewrite_skipped_ms\":17460"))
        #expect(try HistoryEntry(jsonLine: line) == entry)
        #expect(!(try sampleEntry().jsonLine()).contains("rewrite_skipped_ms"))
    }

    @Test func anOrdinaryEntryOmitsTheLimitMarker() throws {
        let line = try sampleEntry().jsonLine()
        #expect(!line.contains("stopped_at_limit"))
        #expect(try HistoryEntry(jsonLine: line).stoppedAtLimit == nil)
    }

    @Test func theListShowsTheResultWhenThereIsOne() {
        let entry = sampleEntry(heard: "send the report", result: "Send the report.")
        #expect(entry.listText == "Send the report.")
        #expect(entry.listTextIsHeard == false)
    }

    @Test func theListFallsBackToWhatWasHeardWhenNothingWasInserted() {
        let entry = sampleEntry(heard: "make this shorter", result: "", outcome: .failed)
        #expect(entry.listText == "make this shorter")
        #expect(entry.listTextIsHeard)
    }

    @Test func theListSaysNoTextWhenNothingWasHeardOrInserted() {
        let entry = sampleEntry(heard: "", result: "", outcome: .failed)
        #expect(entry.listText == "(no text)")
        #expect(entry.listTextIsHeard == false)
    }

    @Test func multilineContentStaysOnOneLine() throws {
        let entry = sampleEntry(heard: "first line\nsecond line", result: "A\n\nB")
        let line = try entry.jsonLine()
        #expect(!line.contains("\n"))
        #expect(try HistoryEntry(jsonLine: line) == entry)
    }

    @Test func outcomeUsesSnakeCaseRawValue() throws {
        let line = try sampleEntry(outcome: .localFallback).jsonLine()
        #expect(line.contains("\"local_fallback\""))
    }

    @Test func dataBoundaryLabelsUseSharedVocabulary() {
        let entry = HistoryEntry(
            timestamp: Date(), modeName: "Email", heard: "hello", result: "Hello.", outcome: .inserted,
            cloudInvolved: true, redaction: false, contextCategories: ["app", "preceding text"])
        #expect(entry.dataBoundaryLabels == ["Cloud rewrite", "App shared", "Preceding text shared"])
    }

    @Test func contextLabelsExcludeRedactionAndUnknownCategories() {
        let entry = HistoryEntry(
            timestamp: Date(), modeName: "Email", heard: "hello", result: "Hello.", outcome: .inserted,
            cloudInvolved: true, redaction: true, contextCategories: ["app", "mystery"])
        #expect(entry.dataBoundaryLabels == ["Cloud rewrite", "Best-effort redaction", "App shared"])
        #expect(entry.contextLabels == ["App shared"])
    }

    @Test func contextLabelsCoverEveryCategoryProducersEmit() {
        let entry = HistoryEntry(
            timestamp: Date(), modeName: "Email", heard: "hello", result: "Hello.", outcome: .inserted,
            cloudInvolved: true, redaction: false,
            contextCategories: ["app", "preceding text"])
        #expect(entry.contextLabels == ["App shared", "Preceding text shared"])
    }
}

struct HistoryRetentionTests {
    @Test func dropsFilesOlderThanRetentionDays() {
        let files = ["2026-06-10.jsonl", "2026-06-13.jsonl", "2026-06-19.jsonl", "2026-06-20.jsonl"]
        let expired = HistoryRetention.expired(dayFiles: files, today: "2026-06-20", retentionDays: 7)
        #expect(expired == ["2026-06-10.jsonl"])            // 06-10 is 10 days old (expires); 06-13 is exactly 7 (kept)
    }

    @Test func zeroRetentionKeepsOnlyToday() {
        let files = ["2026-06-19.jsonl", "2026-06-20.jsonl"]
        #expect(HistoryRetention.expired(dayFiles: files, today: "2026-06-20", retentionDays: 0)
            == ["2026-06-19.jsonl"])
    }

    @Test func ignoresUnparseableNames() {
        let expired = HistoryRetention.expired(
            dayFiles: ["notes.jsonl", "2026-06-01.jsonl"], today: "2026-06-20", retentionDays: 7)
        #expect(expired == ["2026-06-01.jsonl"])
    }
}

struct HistorySearchTests {
    let entries = [
        sampleEntry(heard: "send the report", result: "Send the report.", mode: "Email"),
        sampleEntry(heard: "meeting notes", result: "Meeting notes", mode: "Plain Dictation"),
    ]

    func filter(_ query: String) -> [HistoryEntry] {
        entries.filter { HistorySearch.matches($0, query: query) }
    }

    @Test func emptyQueryReturnsAll() {
        #expect(filter("  ").count == 2)
    }

    @Test func matchesHeardResultAndModeCaseInsensitively() {
        #expect(filter("REPORT").count == 1)
        #expect(filter("plain").count == 1)
        #expect(filter("Meeting notes").count == 1)
        #expect(filter("absent").isEmpty)
    }

    @Test func matchesWhyACommandFailed() {
        var failed = sampleEntry(heard: "deploy prod", result: "~/bin/deploy prod", mode: "Voice Commands", outcome: .commandFailed)
        failed.failureReason = "Deploy failed (exit 2): no such environment"
        #expect(HistorySearch.matches(failed, query: "no such environment"))
    }

    @Test func matchesWhatACommandReported() {
        var done = sampleEntry(heard: "tab inbox", result: "~/bin/tab inbox", mode: "Voice Commands", outcome: .command)
        done.reported = "Switched to Inbox"
        #expect(HistorySearch.matches(done, query: "switched to"))
    }
}

extension HistorySearchTests {
    @Test func matchesTheSummaryButNotTheFacts() {
        var entry = sampleEntry(heard: "open back end", result: "")
        entry.summary = "Opened backend"
        entry.facts = [.init(label: "Session", value: "3f9c-session")]
        #expect(HistorySearch.matches(entry, query: "opened"))
        #expect(!HistorySearch.matches(entry, query: "3f9c"))
    }
}

struct CorrectionSurfaceTests {
    @Test func addingWordIgnoresBlanksAndRecasesCaseInsensitiveDups() {
        var set = DictionarySet().adding(word: "KeyScribe")
        set = set.adding(word: "  ")
        set = set.adding(word: "keyscribe")
        set = set.adding(word: "Parakeet")
        #expect(set.words == ["keyscribe", "Parakeet"])
    }

    @Test func addingLiteralRuleIgnoresBlankHeard() {
        var set = ReplacementsSet().addingLiteral(heard: "github", replace: "GitHub")
        set = set.addingLiteral(heard: "  ", replace: "x")
        #expect(set.rules.count == 1)
        #expect(set.rules.first?.heard == "github")
        #expect(set.rules.first?.regex == false)
    }

    @Test func addingLiteralRuleUpdatesExistingHeardInPlace() {
        var set = ReplacementsSet().addingLiteral(heard: "github", replace: "GitHub")
        set = set.addingLiteral(heard: "wont", replace: "won't")
        set = set.addingLiteral(heard: "GITHUB", replace: "GitHub.com")
        #expect(set.rules.map(\.heard) == ["GITHUB", "wont"])
        #expect(set.rules.first?.replace == "GitHub.com")
        #expect(set.rules.first?.regex == false)
    }

    @Test func addingRegexRuleIgnoresBlankHeard() {
        var set = ReplacementsSet().addingRegex(heard: #"\bfoo\b"#, replace: "bar")
        set = set.addingRegex(heard: "   ", replace: "x")
        #expect(set.rules.count == 1)
        #expect(set.rules.first?.regex == true)
    }

    @Test func addingRegexRuleUpdatesExistingHeardInPlace() {
        var set = ReplacementsSet().addingRegex(heard: #"\bfoo\b"#, replace: "bar")
        set = set.addingRegex(heard: "tail", replace: "t")
        set = set.addingRegex(heard: #"\bfoo\b"#, replace: "baz")
        #expect(set.rules.map(\.heard) == [#"\bfoo\b"#, "tail"])
        #expect(set.rules.first?.replace == "baz")
        #expect(set.rules.first?.regex == true)
    }

    @Test func addingRegexRuleMatchesExistingHeardCaseSensitively() {
        var set = ReplacementsSet().addingRegex(heard: "Foo", replace: "bar")
        set = set.addingRegex(heard: "foo", replace: "baz")
        #expect(set.rules.count == 2)
    }

    @Test func regexAndLiteralDedupAreIndependentKeyspaces() {
        var set = ReplacementsSet().addingLiteral(heard: "foo", replace: "L")
        set = set.addingRegex(heard: "foo", replace: "R")          // regex and literal are separate keyspaces
        #expect(set.rules.count == 2)
    }

    @Test func unifiedAddingDispatchesOnTheRegexFlag() {
        var set = ReplacementsSet().adding(heard: "foo", replace: "bar", regex: true)
        set = set.adding(heard: "baz", replace: "qux", regex: false)
        #expect(set.rules.map(\.regex) == [true, false])
    }

    @Test func storesWriteAndReloadRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-vocab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try DictionaryStore.write(DictionarySet().adding(word: "Parakeet"), to: dir)
        #expect(DictionaryStore.loadOrDefault(supportDir: dir).words == ["Parakeet"])

        try ReplacementsStore.write(ReplacementsSet().addingLiteral(heard: "teh", replace: "the"), to: dir)
        let reloaded = ReplacementsStore.loadOrDefault(supportDir: dir)
        #expect(reloaded.rules.count == 1)
        #expect(reloaded.rules.first?.replace == "the")
    }
}

struct HistoryStoreTests {
    private func tempStore() -> HistoryStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-history-test-\(UUID().uuidString)", isDirectory: true)
        return HistoryStore(supportDir: dir)
    }

    @Test func updateByIdChangesWhatIsOnDiskNowAndKeepsItsPlace() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        var first = sampleEntry(heard: "one", at: 0)
        first.id = "a"
        var second = sampleEntry(heard: "two", at: 10)
        second.id = "b"
        try store.append(first, today: HistoryStore.todayString(date: first.timestamp))
        try store.append(second, today: HistoryStore.todayString(date: second.timestamp))
        var edited = first
        edited.summary = "edited elsewhere"
        #expect(store.replace(first, with: edited))

        let changed = store.update(id: "a", near: first.timestamp) { entry in
            var entry = entry
            entry.steps = [.init(at: entry.timestamp, text: entry.summary ?? "")]
            return entry
        }
        #expect(changed == .updated)
        let entries = store.entries()
        #expect(entries.map(\.heard) == ["two", "one"])
        #expect(entries.last?.steps?.map(\.text) == ["edited elsewhere"])
    }

    @Test func updateOfADeletedEntryReportsNothingChanged() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        var entry = sampleEntry(heard: "one", at: 0)
        entry.id = "a"
        try store.append(entry, today: HistoryStore.todayString(date: entry.timestamp))
        #expect(store.delete(entry) == .deleted)
        #expect(store.update(id: "a", near: entry.timestamp) { $0 } == .notFound)
    }

    @Test func updateOfAnEntryInAFileThatCannotBeReadIsAFailureNotAMissingEntry() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        var entry = sampleEntry(heard: "one", at: 0)
        entry.id = "a"
        let day = HistoryStore.todayString(date: entry.timestamp)
        try store.append(entry, today: day)
        let file = store.dir.appendingPathComponent("\(day).jsonl")
        try Data([0xFF, 0xFE, 0x00]).write(to: file)
        #expect(store.update(id: "a", near: entry.timestamp) { $0 } == .failed)
    }

    @Test func appendThenReadRoundTrips() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "one", at: 0), today: "2026-06-20")
        try store.append(sampleEntry(heard: "two", at: 10), today: "2026-06-20")
        let entries = store.entries()
        #expect(entries.count == 2)
        #expect(entries.first?.heard == "two")              // newest first
        #expect(store.dayFiles() == ["2026-06-20.jsonl"])   // same day → one file
    }

    @Test func entriesSpanMultipleDayFilesNewestFirst() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "older", at: 0), today: "2026-06-19")
        try store.append(sampleEntry(heard: "newer", at: 100), today: "2026-06-20")
        #expect(store.dayFiles().count == 2)
        #expect(store.entries().map(\.heard) == ["newer", "older"])
    }

    @Test func entriesSinceADateReadFromTheDayBeforeItAndKeepOnlyLaterEntries() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        let day = 24.0 * 3600
        func entry(_ heard: String, _ at: Date) -> HistoryEntry {
            HistoryEntry(timestamp: at, modeName: "Agent", heard: heard, result: "", outcome: .inserted,
                         cloudInvolved: false, redaction: false, contextCategories: [])
        }
        try store.append(entry("two days before", since.addingTimeInterval(60)), today: HistoryStore.todayString(date: since.addingTimeInterval(-2 * day)))
        try store.append(entry("filed the day before", since.addingTimeInterval(30)), today: HistoryStore.todayString(date: since.addingTimeInterval(-day)))
        try store.append(entry("before", since.addingTimeInterval(-1)), today: HistoryStore.todayString(date: since))
        try store.append(entry("after", since.addingTimeInterval(1)), today: HistoryStore.todayString(date: since))
        #expect(store.entries(since: since)?.map(\.heard) == ["after", "filed the day before"])
    }

    @Test func entriesSinceADateSayWhenADayCouldNotBeReadAndAnAbsentHistoryIsEmpty() throws {
        let store = tempStore()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.dir.appendingPathComponent("\(HistoryStore.todayString()).jsonl").path)
            try? FileManager.default.removeItem(at: store.dir)
        }
        #expect(store.entries(since: Date().addingTimeInterval(-3600)) == [])
        try store.append(HistoryEntry(
            timestamp: Date(), modeName: "Agent", heard: "kept", result: "", outcome: .inserted,
            cloudInvolved: false, redaction: false, contextCategories: []))
        #expect(store.entries(since: Date().addingTimeInterval(-3600))?.map(\.heard) == ["kept"])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.dir.appendingPathComponent("\(HistoryStore.todayString()).jsonl").path)
        #expect(store.entries(since: Date().addingTimeInterval(-3600)) == nil)
    }

    @Test func entriesLimitReturnsNewestPage() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "a", at: 0), today: "2026-06-20")
        try store.append(sampleEntry(heard: "b", at: 10), today: "2026-06-20")
        try store.append(sampleEntry(heard: "c", at: 20), today: "2026-06-20")
        #expect(store.entries(limit: 2).map(\.heard) == ["c", "b"])
    }

    @Test func entriesLimitCountsOnlyKeptEntriesAcrossDays() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "a", at: 0), today: "2026-06-19")
        try store.append(sampleEntry(heard: "b", at: 10), today: "2026-06-20")
        try store.append(sampleEntry(heard: "skip", at: 20), today: "2026-06-20")
        try store.append(sampleEntry(heard: "skip", at: 30), today: "2026-06-20")
        #expect(store.entries(limit: 2, where: { $0.heard != "skip" }).map(\.heard) == ["b", "a"])
    }

    @Test func entriesLimitFillsThePagePastTrailingMalformedLines() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "a", at: 0), today: "2026-06-20")
        try store.append(sampleEntry(heard: "b", at: 10), today: "2026-06-20")
        try store.append(sampleEntry(heard: "c", at: 20), today: "2026-06-20")
        let file = store.dir.appendingPathComponent("2026-06-20.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{ broken future-schema line\n".utf8))
        try handle.close()
        #expect(store.entries(limit: 2).map(\.heard) == ["c", "b"])
    }

    @Test func entriesLimitStopsBeforeOlderDayFiles() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "old", at: 0), today: "2026-06-18")
        try store.append(sampleEntry(heard: "mid", at: 0), today: "2026-06-19")
        try store.append(sampleEntry(heard: "new", at: 0), today: "2026-06-20")
        #expect(store.entries(limit: 1).map(\.heard) == ["new"])
    }

    @Test func applyRetentionDeletesExpiredDayFiles() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(at: 0), today: "2026-06-01")
        try store.append(sampleEntry(at: 0), today: "2026-06-20")
        let sweep = store.applyRetention(today: "2026-06-20", retentionDays: 7)
        #expect(sweep == HistoryStore.RetentionSweep(removed: ["2026-06-01.jsonl"], failed: []))
        #expect(store.dayFiles() == ["2026-06-20.jsonl"])
    }

    @Test func applyRetentionReportsDayFilesItCouldNotDelete() throws {
        let store = tempStore()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.dir.path)
            try? FileManager.default.removeItem(at: store.dir)
        }
        try store.append(sampleEntry(at: 0), today: "2026-06-01")
        try store.append(sampleEntry(at: 0), today: "2026-06-20")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.dir.path)

        let sweep = store.applyRetention(today: "2026-06-20", retentionDays: 7)

        #expect(sweep == HistoryStore.RetentionSweep(removed: [], failed: ["2026-06-01.jsonl"]))
        #expect(store.dayFiles() == ["2026-06-01.jsonl", "2026-06-20.jsonl"])
    }

    @Test func applyRetentionReportsAHistoryFolderItCannotList() throws {
        let store = tempStore()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.dir.path)
            try? FileManager.default.removeItem(at: store.dir)
        }
        try store.append(sampleEntry(at: 0), today: "2026-06-01")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.dir.path)

        let sweep = store.applyRetention(today: "2026-06-20", retentionDays: 7)

        #expect(!sweep.succeeded)
    }

    @Test func applyRetentionReportsAHistoryFolderBehindAnInaccessibleParent() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-history-parent-\(UUID().uuidString)", isDirectory: true)
        let store = HistoryStore(supportDir: support)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: support.path)
            try? FileManager.default.removeItem(at: support)
        }
        try store.append(sampleEntry(at: 0), today: "2026-06-01")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: support.path)

        let sweep = store.applyRetention(today: "2026-06-20", retentionDays: 7)

        #expect(!sweep.succeeded)
    }

    @Test func replaceRewritesTheMatchingEntryInPlace() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let started = sampleEntry(heard: "run deploy", mode: "Voice Commands", outcome: .commandStarted, at: 0)
        let later = sampleEntry(heard: "later", at: 10)
        try store.append(started, today: "2026-06-20")
        try store.append(later, today: "2026-06-20")
        var failed = started
        failed.outcome = .commandFailed
        failed.failureReason = "Deploy failed (exit 2)."
        #expect(store.replace(started, with: failed))
        #expect(store.entries().map(\.outcome) == [.inserted, .commandFailed])
        #expect(store.entries().last?.failureReason == "Deploy failed (exit 2).")
        #expect(!store.replace(started, with: failed))
    }

    @Test func anEntryCanStillBeDeletedAfterItsCommandFinished() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let started = sampleEntry(heard: "run deploy", mode: "Voice Commands", outcome: .commandStarted, at: 0)
        let later = sampleEntry(heard: "later", at: 10)
        try store.append(started, today: "2026-06-20")
        try store.append(later, today: "2026-06-20")
        var failed = started
        failed.outcome = .commandFailed
        failed.failureReason = "Deploy failed (exit 2)."
        #expect(store.replace(started, with: failed))
        #expect(store.delete(started) == .deleted)
        #expect(store.entries().map(\.heard) == ["later"])
    }

    @Test func aQuestionAnsweredByClickCanStillBeDeletedFromItsEarlierCopy() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        var asked = sampleEntry(heard: "switch to mail", result: "Asked to choose: 1. Personal Mail, 2. Work Mail",
                                mode: "Voice Commands", outcome: .commandNeedsChoice)
        asked.id = "question"
        try store.append(asked, today: "2026-06-20")
        var answered = asked
        answered.outcome = .command
        answered.result = "Selected Work Mail for \u{201C}switch to mail\u{201D}: Opens Work Mail."
        #expect(store.replace(asked, with: answered))
        #expect(store.delete(asked) == .deleted)
        #expect(store.entries().isEmpty)
    }

    @Test func repeatedIdenticalCommandsAreDeletedOneAtATimeByTheirIds() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        var first = sampleEntry(heard: "go back", result: "Returns to Mail.", mode: "Voice Commands", outcome: .command)
        first.id = "first"
        var second = first
        second.id = "second"
        try store.append(first, today: "2026-06-20")
        try store.append(second, today: "2026-06-20")
        #expect(store.delete(second) == .deleted)
        #expect(store.entries().map(\.id) == ["first"])
    }

    @Test func anEntryWithoutAnIdStillNeedsItsResultToMatch() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let old = sampleEntry(heard: "run deploy", result: "~/bin/deploy", mode: "Voice Commands", outcome: .command)
        var other = old
        other.result = "~/bin/other"
        try store.append(old, today: "2026-06-20")
        #expect(store.delete(other) != .deleted)
        #expect(store.entries().count == 1)
    }

    @Test func choiceOutcomesAreNeutralCommandsThatRoundTrip() throws {
        for outcome in [HistoryEntry.Outcome.commandNeedsChoice, .commandCancelled] {
            #expect(outcome.isCommand)
            var entry = sampleEntry(mode: "Voice Commands", outcome: outcome)
            entry.id = "abc"
            #expect(try HistoryEntry(jsonLine: entry.jsonLine()) == entry)
        }
        #expect(HistoryEntry.Outcome.commandNeedsChoice.rawValue == "command_needs_choice")
        #expect(HistoryEntry.Outcome.commandCancelled.rawValue == "command_cancelled")
    }

    @Test func deletingMatchesOnlyTheSameRecord() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let started = sampleEntry(heard: "run deploy", mode: "Voice Commands", outcome: .commandStarted, at: 0)
        try store.append(started, today: "2026-06-20")
        var other = started
        other.heard = "run backup"
        #expect(store.delete(other) == .notFound)
        #expect(store.entries().count == 1)
    }

    @Test func replaceFindsAnEntryWhoseTimestampHadFractionalSeconds() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let started = sampleEntry(heard: "run deploy", outcome: .commandStarted, at: 0.75)
        try store.append(started, today: "2026-06-20")
        var done = started
        done.outcome = .command
        #expect(store.replace(started, with: done))
        #expect(store.entries().map(\.outcome) == [.command])
    }

    @Test func deleteRemovesOnlyTheMatchingEntry() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let keep = sampleEntry(heard: "keep", at: 0)
        let drop = sampleEntry(heard: "drop", at: 10)
        try store.append(keep, today: "2026-06-20")
        try store.append(drop, today: "2026-06-20")
        #expect(store.delete(drop) == .deleted)
        #expect(store.entries().map(\.heard) == ["keep"])
    }

    @Test func deleteRemovesTheDayFileWhenItBecomesEmpty() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let only = sampleEntry(heard: "only", at: 0)
        try store.append(only, today: "2026-06-19")
        try store.append(sampleEntry(heard: "newer", at: 0), today: "2026-06-20")
        #expect(store.delete(only) == .deleted)
        #expect(store.dayFiles() == ["2026-06-20.jsonl"])
    }

    @Test func deleteFindsTheEntryInItsTimestampDayFile() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let entry = sampleEntry(heard: "target", at: 0)
        try store.append(entry, today: HistoryStore.todayString(date: entry.timestamp))
        try store.append(sampleEntry(heard: "other-day", at: 0), today: "2099-01-01")
        #expect(store.delete(entry) == .deleted)
        #expect(store.entries().map(\.heard) == ["other-day"])
        #expect(store.dayFiles() == ["2099-01-01.jsonl"])
    }

    @Test func deleteReportsFailureWhenTheRewriteFails() throws {
        let store = tempStore()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.dir.path)
            try? FileManager.default.removeItem(at: store.dir)
        }
        let keep = sampleEntry(heard: "keep", at: 0)
        let drop = sampleEntry(heard: "drop", at: 10)
        try store.append(keep, today: "2026-06-20")
        try store.append(drop, today: "2026-06-20")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.dir.path)

        #expect(store.delete(drop) == .writeFailed)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.dir.path)
        #expect(Set(store.entries().map(\.heard)) == ["keep", "drop"])
    }

    @Test func deleteReturnsNotFoundWhenNoEntryMatches() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "present", at: 0), today: "2026-06-20")
        #expect(store.delete(sampleEntry(heard: "absent", at: 99)) == .notFound)
        #expect(store.entries().count == 1)
    }

    @Test func deleteRemovesOnlyOneOfTwoIdenticalSameSecondEntries() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        let dup = sampleEntry(heard: "same", result: "Same.", at: 0)
        try store.append(dup, today: "2026-06-20")
        try store.append(dup, today: "2026-06-20")
        #expect(store.delete(dup) == .deleted)
        #expect(store.entries().count == 1)
        #expect(store.entries().first?.heard == "same")
    }

    @Test func appendHealsMissingTrailingNewline() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "first", at: 0), today: "2026-06-20")
        let file = store.dir.appendingPathComponent("2026-06-20.jsonl")
        var content = try String(contentsOf: file, encoding: .utf8)
        while content.hasSuffix("\n") { content.removeLast() }
        try Data(content.utf8).write(to: file)
        try store.append(sampleEntry(heard: "second", at: 10), today: "2026-06-20")
        #expect(Set(store.entries().map(\.heard)) == ["first", "second"])
    }

    @Test func appendDoesNotFallbackOverwriteExistingUnreadableFile() throws {
        let store = tempStore()
        defer { try? FileManager.default.removeItem(at: store.dir) }
        try store.append(sampleEntry(heard: "first", at: 0), today: "2026-06-20")
        let file = store.dir.appendingPathComponent("2026-06-20.jsonl")
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

        #expect(throws: (any Error).self) {
            try store.append(sampleEntry(heard: "second", at: 10), today: "2026-06-20")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect((try Data(contentsOf: file)) == before)
    }
}
