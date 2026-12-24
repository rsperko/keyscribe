import AVFoundation
import KeyScribeKit
import Foundation

@MainActor
protocol SpeechSynthesizing: AnyObject {
    var onStarted: (() -> Void)? { get set }
    var onFinished: (() -> Void)? { get set }
    var isSpeaking: Bool { get }
    func speak(_ line: SpokenLine, voice: String?)
    func stop()
    var attempt: String? { get }
    var reader: SpokenAttempt.Reader? { get }
    var macOSReason: String? { get }
    var reading: SpokenReading? { get }
}

extension SpeechSynthesizing {
    func speak(_ text: String, voice: String?) { speak(SpokenLine(lead: nil, body: text), voice: voice) }
    var attempt: String? { nil }
    var reader: SpokenAttempt.Reader? { nil }
    var macOSReason: String? { nil }
    var reading: SpokenReading? { nil }
}

protocol UtteranceSpeaker: AnyObject {
    var delegate: (any AVSpeechSynthesizerDelegate)? { get set }
    func speak(_ utterance: AVSpeechUtterance)
    @discardableResult func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool
}

extension AVSpeechSynthesizer: UtteranceSpeaker {}

@MainActor
final class SystemSpeech: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate {
    private let synthesizer: any UtteranceSpeaker
    private var queued: [AVSpeechUtterance] = []
    private var startReported = false
    var onStarted: (() -> Void)?
    var onFinished: (() -> Void)?

    init(synthesizer: any UtteranceSpeaker = AVSpeechSynthesizer()) {
        self.synthesizer = synthesizer
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool { !queued.isEmpty }

    func speak(_ line: SpokenLine, voice: String?) {
        stop()
        let chosen = voice.flatMap(AVSpeechSynthesisVoice.init(identifier:))
        let utterances = [line.lead, line.body].compactMap { $0 }.map { text in
            let utterance = AVSpeechUtterance(string: text)
            if let chosen { utterance.voice = chosen }
            return utterance
        }
        if utterances.count > 1 { utterances[0].postUtteranceDelay = SpokenResult.leadPause }
        queued = utterances
        startReported = false
        for utterance in utterances { synthesizer.speak(utterance) }
    }

    func stop() {
        guard !queued.isEmpty else { return }
        queued = []
        synthesizer.stopSpeaking(at: .immediate)
        onFinished?()
    }

    private func isQueued(_ utterance: ObjectIdentifier) -> Bool {
        queued.contains { ObjectIdentifier($0) == utterance }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let started = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.isQueued(started), !self.startReported else { return }
            self.startReported = true
            self.onStarted?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let last = self.queued.last, ObjectIdentifier(last) == finished else { return }
            self.ended()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelled = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.isQueued(cancelled) else { return }
            self.stop()
        }
    }

    private func ended() {
        queued = []
        onFinished?()
    }
}

@MainActor
final class SpeechSilencer {
    static let shared = SpeechSilencer()

    private final class Entry {
        weak var speech: (any SpeechSynthesizing)?
        init(_ speech: any SpeechSynthesizing) { self.speech = speech }
    }

    private var entries: [Entry] = []
    private weak var owner: (any SpeechSynthesizing)?
    private var claiming = false
    private var resuming = false
    private var dictationHUDVisible = false
    var onAvailableFirst: (() -> Void)?
    var onAvailable: (() -> Void)?
    var onBusy: (() -> Void)?
    private(set) var isRecording = false
    var isBusy: Bool { isRecording || dictationHUDVisible }

    func register(_ speech: any SpeechSynthesizing) {
        entries = entries.filter { $0.speech != nil }
        entries.append(Entry(speech))
    }

    func registered<S: SpeechSynthesizing>(_ speech: S) -> S {
        register(speech)
        return speech
    }

    func speak(_ text: String, voice: String?, with speech: any SpeechSynthesizing, resumingInterrupted: Bool = false) {
        speak(SpokenLine(lead: nil, body: text), voice: voice, with: speech, resumingInterrupted: resumingInterrupted)
    }

    func speak(_ line: SpokenLine, voice: String?, with speech: any SpeechSynthesizing, resumingInterrupted: Bool = false) {
        guard !isRecording else { return }
        owner = speech
        claiming = true
        resuming = resumingInterrupted
        entries = entries.filter { $0.speech != nil }
        for entry in entries where entry.speech !== speech { entry.speech?.stop() }
        claiming = false
        resuming = false
        speech.speak(line, voice: voice)
    }

    var mayInterrupt: Bool { !isRecording && !claiming && !dictationHUDVisible }
    var resumesInterrupted: Bool { claiming && resuming }

    private func available() {
        onAvailableFirst?()
        onAvailable?()
    }

    func isAvailable(for speech: any SpeechSynthesizing) -> Bool {
        guard !isRecording, !claiming, !dictationHUDVisible else { return false }
        guard let owner, owner !== speech else { return true }
        return !owner.isSpeaking
    }

    func dictationHUD(visible: Bool) {
        guard visible != dictationHUDVisible else { return }
        dictationHUDVisible = visible
        if !visible {
            available()
            return
        }
        entries = entries.filter { $0.speech != nil }
        for entry in entries { entry.speech?.stop() }
        onBusy?()
    }

    func released(_ speech: any SpeechSynthesizing) {
        if owner === speech { owner = nil }
        available()
    }

    private var recordingActivity: Int?

    func recordingStarted() {
        isRecording = true
        if recordingActivity == nil { recordingActivity = HardwareActivity.begin(.recording) }
        entries = entries.filter { $0.speech != nil }
        for entry in entries { entry.speech?.stop() }
        onBusy?()
    }

    func recordingEnded() {
        guard isRecording else { return }
        isRecording = false
        if let recordingActivity { HardwareActivity.end(recordingActivity) }
        recordingActivity = nil
        available()
    }
}

@MainActor
protocol AudioPlaying: AnyObject {
    var onFinished: (() -> Void)? { get set }
    var isPlaying: Bool { get }
    var lastPlaybackFailed: Bool { get }
    func play(_ audio: Data) -> Bool
    func stop()
}

@MainActor
final class WAVPlayer: NSObject, AudioPlaying, AVAudioPlayerDelegate {
    private let start: (AVAudioPlayer) -> Bool
    private var player: AVAudioPlayer?
    var onFinished: (() -> Void)?
    private(set) var lastPlaybackFailed = false

    init(start: @escaping (AVAudioPlayer) -> Bool = { $0.play() }) {
        self.start = start
    }

    var isPlaying: Bool { player?.isPlaying ?? false }
    var current: AVAudioPlayer? { player }

    func play(_ audio: Data) -> Bool {
        stop()
        lastPlaybackFailed = false
        guard let player = try? AVAudioPlayer(data: audio) else { return false }
        self.player = player
        player.delegate = self
        return start(player)
    }

    func stop() {
        player?.stop()
        player = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in self.ended(finished, failed: !flag) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let failed = ObjectIdentifier(player)
        Task { @MainActor in
            Log.agents.error("natural voice playback failed to decode")
            self.ended(failed, failed: true)
        }
    }

    private func ended(_ finished: ObjectIdentifier, failed: Bool) {
        guard let current = player, ObjectIdentifier(current) == finished else { return }
        lastPlaybackFailed = failed
        current.stop()
        player = nil
        onFinished?()
    }
}

@MainActor
final class NaturalSpeech: SpeechSynthesizing {
    private enum Source { case making, player, fallback }

    private let ready: () -> Bool
    private let synthesize: @Sendable (String, String) async throws -> SpokenAudio
    private let player: any AudioPlaying
    private let fallback: any SpeechSynthesizing
    private let outcome: (_ natural: Bool, _ reason: String?, _ attempt: String?) -> Void
    private let fallbackLimit: (String) -> Duration
    private let synthesisLimit: (String) -> Duration
    private let unfinished = UnfinishedSyntheses()
    private var making: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var active: Source?
    private let attempts: SpokenAttempts?
    private let details: @Sendable (Bool) -> [SpokenAttempt.Detail]
    private let busyWait: Duration
    private let sentenceAtATime: Bool
    private let followingLimit: (String) -> Duration
    private var playingSentence: SpokenLine?
    private var startReported = false
    private var following: [String] = []
    private var prepared: [SpokenAudio] = []
    private var restFailure: (reason: SpokenFallback, check: SpokenStepCheck?)?
    private var awaitingNext = false
    private var prefetch: Task<Void, Never>?
    private(set) var attempt: String?
    private var current = SpokenReading()
    var reading: SpokenReading? { current }
    var macOSReason: String? { current.fallback?.reason }
    var onStarted: (() -> Void)?
    var onFinished: (() -> Void)?

    init(
        ready: @escaping () -> Bool, synthesize: @escaping @Sendable (String, String) async throws -> SpokenAudio,
        player: any AudioPlaying = WAVPlayer(), fallback: any SpeechSynthesizing = SystemSpeech(),
        outcome: @escaping (_ natural: Bool, _ reason: String?, _ attempt: String?) -> Void = { _, _, _ in },
        fallbackLimit: @escaping (String) -> Duration = NaturalSpeech.fallbackLimit,
        synthesisLimit: @escaping (String) -> Duration = NaturalSpeech.fallbackLimit,
        attempts: SpokenAttempts? = nil, busyWait: Duration = NaturalSpeech.busyWait,
        details: @escaping @Sendable (Bool) -> [SpokenAttempt.Detail] = SpokenAttempts.environment,
        followingLimit: @escaping (String) -> Duration = NaturalSpeech.followingLimit, sentenceAtATime: Bool = false
    ) {
        self.attempts = attempts
        self.followingLimit = followingLimit
        self.sentenceAtATime = sentenceAtATime
        self.busyWait = busyWait
        self.details = details
        self.ready = ready
        self.synthesize = synthesize
        self.player = player
        self.fallback = fallback
        self.outcome = outcome
        self.fallbackLimit = fallbackLimit
        self.synthesisLimit = synthesisLimit
        player.onFinished = { [weak self] in
            guard let self, self.active == .player else { return }
            if self.sentenceAtATime, self.player.lastPlaybackFailed, let sentence = self.playingSentence {
                return self.readWithMacOS(
                    SpokenLine(lead: sentence.lead, body: ([sentence.body] + self.following).joined(separator: " ")),
                    because: .failed)
            }
            guard self.following.isEmpty else { return self.playFollowing() }
            self.record { $0.playback = self.player.lastPlaybackFailed ? .failed : .finished }
            self.current.apply(.ended(self.player.lastPlaybackFailed ? .failed : .finished))
            self.attempts?.ended(self.attempt)
            self.ended(.player)
        }
        fallback.onStarted = { [weak self] in
            guard let self, self.active == .fallback else { return }
            self.record { $0.playback = .playing }
            self.reportStarted()
        }
        fallback.onFinished = { [weak self] in
            guard let self, self.active == .fallback else { return }
            self.record { $0.playback = .finished }
            self.current.apply(.ended(.finished))
            self.attempts?.ended(self.attempt)
            self.ended(.fallback)
        }
    }

    var isSpeaking: Bool { active != nil }
    var reader: SpokenAttempt.Reader? {
        switch active {
        case .player: .natural
        case .fallback: .macOS
        case .making, nil: nil
        }
    }
    var unfinishedSyntheses: Int { unfinished.count }

    private static let unfinishedLimit = 2
    static let busyWait: Duration = .seconds(2)

    private struct UnusablePart: Error {
        let text: String
        let unusable: SpokenAudio.Unusable
    }

    private struct Unjoinable: Error {}

    nonisolated private static func waitingWhileBusy<T: Sendable>(
        until deadline: ContinuousClock.Instant, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        while true {
            try Task.checkCancellation()
            do {
                return try await work()
            } catch is WorkBusy where ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    nonisolated private static func part(
        _ text: String, voice: String, pauseAfter: TimeInterval = 0, until deadline: ContinuousClock.Instant,
        _ synthesize: @escaping @Sendable (String, String) async throws -> SpokenAudio
    ) async throws -> SpokenPart {
        do {
            let audio = try await waitingWhileBusy(until: deadline) { try await synthesize(text, voice) }
            return SpokenPart(text: text, audio: audio, pauseAfter: pauseAfter)
        } catch let unusable as SpokenAudio.Unusable {
            throw UnusablePart(text: text, unusable: unusable)
        }
    }

    nonisolated static func followingLimit(_ text: String) -> Duration {
        .seconds(3) + .milliseconds(200 * text.split(whereSeparator: { $0.isWhitespace }).count)
    }

    nonisolated static func fallbackLimit(_ text: String) -> Duration {
        .seconds(10) + .milliseconds(600 * text.split(whereSeparator: { $0.isWhitespace }).count)
    }

    func speak(_ line: SpokenLine, voice: String?) {
        silence()
        let voice = SpokenVoices.resolved(voice)
        let sentences = sentenceAtATime ? SpokenSentences.split(line.body) : []
        let first = sentences.count > 1 ? sentences[0] : line.body
        following = sentences.count > 1 ? Array(sentences.dropFirst()) : []
        current = SpokenReading()
        attempt = attempts?.begin(text: line.text, voice: voice)
        if unfinished.count > 0 { record { $0.notes.append("Started while an earlier synthesis was still finishing.") } }
        guard ready() else { return speakWholeWithFallback(line, because: .notInstalled) }
        guard unfinished.count < Self.unfinishedLimit else { return speakWholeWithFallback(line, because: .stillFinishing) }
        let synthesize = synthesize
        let unfinished = unfinished
        let lead = line.lead
        let limit = synthesisLimit(SpokenLine(lead: lead, body: first).text)
        let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        active = .making
        let began = ContinuousClock.now
        unfinished.begin()
        let started = StartedTask()
        let busyWait = busyWait
        let details = details
        started.task = Task { [weak self] in
            let made: Result<([SpokenPart], Data, [SpokenAttempt.Detail]), any Error>
            do {
                made = .success(try await runWithDeadline(
                    seconds: seconds,
                    operation: {
                        let deadline = ContinuousClock.now + busyWait
                        var parts: [SpokenPart] = []
                        if let lead { parts.append(try await Self.part(lead, voice: voice, pauseAfter: SpokenResult.leadPause, until: deadline, synthesize)) }
                        parts.append(try await Self.part(first, voice: voice, until: deadline, synthesize))
                        guard let wav = SpokenAudio.wav(parts) else { throw Unjoinable() }
                        return (parts, wav, details(true))
                    },
                    onSettled: { unfinished.end() }))
            } catch {
                made = .failure(error)
            }
            guard !Task.isCancelled, let self, self.making == started.task else { return }
            self.making = nil
            var reason = Self.reason(for: made.map(\.1))
            if case .success(let (parts, wav, details)) = made {
                self.record { $0.details = details }
                self.added(parts, played: wav)
                self.active = .player
                self.playingSentence = SpokenLine(lead: lead, body: first)
                if self.player.play(wav) {
                    self.current.apply(.naturalStarted(renderMillis: Self.millis(since: began)))
                    self.record {
                        $0.reader = .natural
                        $0.playback = .playing
                    }
                    self.outcome(true, nil, self.attempt)
                    self.reportStarted()
                    self.prepareFollowing(voice: voice)
                    return
                }
                reason = .couldNotPlay
            } else if case .failure(let error as UnusablePart) = made, let audio = error.unusable.audio {
                self.added([SpokenPart(text: error.text, audio: audio)], played: audio.wav)
            } else if case .failure(let error as SpokenAudio.EmptyStep) = made {
                self.fellBackOnEmptyStep(error.check)
            }
            Log.agents.error("natural voice unavailable; using the system voice")
            self.outcome(false, reason.reason, self.attempt)
            self.speakWholeWithFallback(line, because: reason)
        }
        making = started.task
    }

    private static func reason(for made: Result<Data, any Error>) -> SpokenFallback {
        guard case .failure(let error) = made else { return .failed }
        return reason(for: error)
    }

    private static func reason(for error: any Error) -> SpokenFallback {
        switch error {
        case let part as UnusablePart: .unusable(part.unusable.problem)
        case let unusable as SpokenAudio.Unusable: .unusable(unusable.problem)
        case is SpokenAudio.EmptyStep: .emptyStep
        case is WorkBusy: .busy
        case is DeadlineExceeded: .tooSlow
        case is KokoroVoice.NotInstalled: .notInstalled
        default: .failed
        }
    }

    static func millis(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    private func record(_ change: (inout SpokenAttempt) -> Void) {
        guard let attempt else { return }
        attempts?.update(attempt, change)
    }

    private func added(_ parts: [SpokenPart], played: Data) {
        attempts?.addSegments(attempt, parts, played: played)
        for check in parts.compactMap(\.audio.synthesis?.stepCheck) { current.apply(.checked(check)) }
    }

    private func fellBackOnEmptyStep(_ check: SpokenStepCheck) {
        record { $0.fallbackStepCheck = check }
        current.apply(.checked(check))
    }

    private func speakWholeWithFallback(_ line: SpokenLine, because reason: SpokenFallback) {
        following = []
        speakWithFallback(line, because: reason)
    }

    private func prepareFollowing(voice: String) {
        let texts = following
        guard !texts.isEmpty else { return }
        let synthesize = synthesize
        let busyWait = busyWait
        let unfinished = unfinished
        let limits = texts.map(followingLimit)
        let started = StartedTask()
        started.task = Task { [weak self] in
            for (text, limit) in zip(texts, limits) {
                let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
                unfinished.begin()
                let audio: SpokenAudio?
                var failure: (any Error)?
                do {
                    audio = try await runWithDeadline(
                        seconds: seconds,
                        operation: { try await Self.waitingWhileBusy(until: ContinuousClock.now + busyWait) { try await synthesize(text, voice) } },
                        onSettled: { unfinished.end() })
                } catch {
                    audio = nil
                    failure = error
                }
                guard !Task.isCancelled, let self, self.prefetch == started.task else { return }
                if let audio {
                    self.prepared.append(audio)
                } else {
                    self.restFailure = (failure.map(Self.reason(for:)) ?? .failed, (failure as? SpokenAudio.EmptyStep)?.check)
                }
                if self.awaitingNext {
                    self.awaitingNext = false
                    self.playFollowing()
                }
                if audio == nil { return }
            }
        }
        prefetch = started.task
    }

    private func playFollowing() {
        if !prepared.isEmpty {
            let audio = prepared.removeFirst()
            let sentence = following.removeFirst()
            if player.play(audio.wav) {
                playingSentence = SpokenLine(lead: nil, body: sentence)
                added([SpokenPart(text: sentence, audio: audio)], played: audio.wav)
                return
            }
            following.insert(sentence, at: 0)
            restFailure = (.failed, nil)
        }
        guard let restFailure else {
            awaitingNext = true
            return
        }
        if let check = restFailure.check { fellBackOnEmptyStep(check) }
        readWithMacOS(SpokenLine(lead: nil, body: following.joined(separator: " ")), because: restFailure.reason)
    }

    private func readWithMacOS(_ line: SpokenLine, because reason: SpokenFallback) {
        following = []
        prepared = []
        playingSentence = nil
        prefetch?.cancel()
        prefetch = nil
        Log.agents.error("natural voice could not read a sentence; using the system voice")
        speakWithFallback(line, because: reason)
    }

    private func reportStarted() {
        guard !startReported else { return }
        startReported = true
        onStarted?()
    }

    private func speakWithFallback(_ line: SpokenLine, because reason: SpokenFallback) {
        current.apply(.fellBack(reason))
        record {
            $0.reader = .macOS
            $0.macOSReason = reason.reason
            if $0.details.isEmpty { $0.details = details(false) }
        }
        active = .fallback
        fallback.speak(line, voice: nil)
        let limit = fallbackLimit(line.text)
        let started = StartedTask()
        started.task = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, self.watchdog == started.task, self.active == .fallback else { return }
            Log.agents.error("system voice did not finish; ending it")
            self.record { $0.playback = .failed }
            self.current.apply(.ended(.failed))
            self.stop()
        }
        watchdog = started.task
    }

    func stop() {
        let wasSpeaking = active != nil
        silence()
        if wasSpeaking { onFinished?() }
    }

    private func silence() {
        if active != nil {
            record { if $0.playback == .playing { $0.playback = .interrupted } }
            current.apply(.ended(.interrupted))
            attempts?.ended(attempt)
        }
        active = nil
        making?.cancel()
        making = nil
        prefetch?.cancel()
        prefetch = nil
        following = []
        prepared = []
        playingSentence = nil
        startReported = false
        restFailure = nil
        awaitingNext = false
        watchdog?.cancel()
        watchdog = nil
        player.stop()
        fallback.stop()
    }

    private func ended(_ source: Source) {
        guard active == source else { return }
        active = nil
        watchdog?.cancel()
        watchdog = nil
        onFinished?()
    }
}

// Lets a task check that it is still the one its owner keeps, which it cannot name from inside itself.
@MainActor private final class StartedTask {
    var task: Task<Void, Never>?
}

private final class UnfinishedSyntheses: @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    var count: Int { lock.withLock { running } }
    func begin() { lock.withLock { running += 1 } }
    func end() { lock.withLock { running -= 1 } }
}
