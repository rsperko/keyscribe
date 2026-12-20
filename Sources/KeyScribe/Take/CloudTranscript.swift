import Foundation
import KeyScribeKit

@MainActor
protocol CloudTranscriptHost: OnDeviceTranscriptHost {
    var cloudSpeechChoice: CloudSpeechChoice? { get }
    var cloudSpeechEnabled: Bool { get }
    var cloudSpeechIsRealTake: Bool { get }
    var cloudSpeechTooLong: Bool { get }
    var cloudSpeechPressRefusal: CloudTranscriptionPolicy.Refusal? { get }
    var targetMayHoldSecureText: Bool { get }
    var hudTitle: String { get }
    func cloudSpeechConnection(id: String) -> Connection?
    func permitsCloudSpeech(_ connection: Connection) -> Bool
    func confirmSecureTarget()
    func noteSpeechAudio(_ audio: SpeechAudio)
    func noteBackupSpeechText()
}

@MainActor
final class CloudTranscript: TranscriptSource {
    weak var host: CloudTranscriptHost?
    private let backup: OnDeviceTranscript
    private let uploader: any CloudSpeechTranscribing
    private let hud: HUDChannel
    private var waiting: UploadWait?
    var escapeDelayOverride: Duration?

    private enum UploadResult: Sendable {
        case heard(String)
        case backup
    }

    @MainActor private final class UploadWait {
        var presentation: HUDState
        var chooseBackup: (() -> Void)?

        init(_ presentation: HUDState) { self.presentation = presentation }
    }

    enum RecordingAdmission {
        case allowed(connection: Connection, host: String, cap: Double)
        case refused(CloudTranscriptionPolicy.Refusal)
    }

    static func escapeDelay(shape: CloudSpeechShape, model: String, wavByteCount: Int) -> Duration {
        let bytes = CloudSpeechRequest.bodyByteCount(shape: shape, model: model, wavByteCount: wavByteCount, boundary: UUID().uuidString)
        return .seconds(3 + Double(bytes) / 425_000)
    }

    init(backup: OnDeviceTranscript, uploader: any CloudSpeechTranscribing, hud: HUDChannel) {
        self.backup = backup
        self.uploader = uploader
        self.hud = hud
    }

    private func facts(
        sampleRate: Int, audioSeconds: Double? = 0, speechConfirmed: Bool = true, passwordFieldAtRelease: Bool = false
    ) -> CloudTranscriptionPolicy.Facts {
        let choice = host?.cloudSpeechChoice
        let connection = choice.flatMap { $0.connection.isEmpty ? nil : host?.cloudSpeechConnection(id: $0.connection) }
        return .init(
            available: host?.cloudSpeechEnabled == true, connection: connection, model: choice?.model ?? "",
            permits: connection.map { host?.permitsCloudSpeech($0) == true } ?? false,
            passwordFieldAtPress: host?.targetMayHoldSecureText == true, passwordFieldAtRelease: passwordFieldAtRelease,
            speechConfirmed: speechConfirmed, audioSeconds: audioSeconds, sampleRate: sampleRate, online: uploader.isOnline,
            realTake: host?.cloudSpeechIsRealTake == true, credentialReady: true)
    }

    func recordingAdmission(sampleRate: Int) -> RecordingAdmission {
        let facts = facts(sampleRate: sampleRate)
        if facts.passwordFieldAtPress { return .refused(.passwordField) }
        if let refusal = CloudTranscriptionPolicy.refusal(facts) { return .refused(refusal) }
        guard let connection = facts.connection,
              let host = CloudSpeechRequest.endpoint(for: connection)?.host,
              let shape = CloudSpeechModels.shape(for: connection.provider) else { return .refused(.connectionIssue) }
        return .allowed(connection: connection, host: host, cap: CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: sampleRate))
    }

    func preconnect(connection: Connection) async { await uploader.preconnect(connection: connection) }

    func transcribeOnThisMac() {
        guard let waiting, hud.lastPresented == waiting.presentation, waiting.presentation.offersBackupTranscription else { return }
        waiting.chooseBackup?()
    }

    func acquire(_ audio: TakeAudio, modeSettled: Bool, release: TakeRelease) async -> TranscriptOutcome {
        func abandon() -> TranscriptOutcome {
            audio.removeWAV()
            return .abandoned
        }
        guard let host, let choice = host.cloudSpeechChoice, release.isCurrent() else { return abandon() }
        if !modeSettled { await host.settleModeAndTarget() }
        guard release.isCurrent() else { return abandon() }
        let passwordFieldAtRelease = await release.passwordFieldAtRelease.value
        guard release.isCurrent() else { return abandon() }
        if passwordFieldAtRelease { host.confirmSecureTarget() }
        var facts = facts(sampleRate: audio.sampleRate, audioSeconds: host.cloudSpeechTooLong ? nil : audio.audioSeconds,
                          speechConfirmed: audio.reading?.modelUsed == true && audio.reading?.presence == .speech,
                          passwordFieldAtRelease: passwordFieldAtRelease)
        let service = facts.connection?.name ?? choice.model
        let destination = facts.connection.flatMap { CloudSpeechRequest.endpoint(for: $0)?.host }
        func useBackup(reason: String? = nil) async -> TranscriptOutcome {
            guard release.isCurrent() else { return abandon() }
            if let reason {
                host.noteSpeechAudio(.init(fate: .notSent, host: destination, reason: reason,
                                           service: service, model: choice.model, textSource: .none))
            }
            hud.present(host.transcribingHUD)
            let outcome = await backup.acquire(audio, modeSettled: true, release: release)
            if release.isCurrent(), case .heard(let raw) = outcome, raw.contains(where: { !$0.isWhitespace }) {
                host.noteBackupSpeechText()
            }
            return outcome
        }
        if facts.passwordFieldAtPress || facts.passwordFieldAtRelease {
            return await useBackup(reason: DataBoundary.speechRefusalReason(.passwordField, service: service))
        }
        if let refusal = host.cloudSpeechPressRefusal ?? CloudTranscriptionPolicy.refusal(facts) {
            return await useBackup(reason: DataBoundary.speechRefusalReason(refusal, service: service))
        }
        guard release.lease.stillWanted() else { return await useBackup(reason: DataBoundary.speechMicrophoneStoppedReason) }
        guard let connection = facts.connection, let destination, let shape = CloudSpeechModels.shape(for: connection.provider) else {
            return await useBackup(reason: DataBoundary.speechRefusalReason(.connectionIssue, service: service))
        }

        let credential: String?
        do {
            credential = try await uploader.credential(for: connection)
            facts.credentialReady = CloudSpeechUploader.credentialReady(credential, for: connection)
        } catch {
            credential = nil
            facts.credentialReady = false
        }
        guard release.isCurrent() else { return abandon() }
        facts.available = host.cloudSpeechEnabled
        if let refusal = CloudTranscriptionPolicy.refusal(facts) {
            return await useBackup(reason: DataBoundary.speechRefusalReason(refusal, service: service))
        }
        guard release.lease.stillWanted() else { return await useBackup(reason: DataBoundary.speechMicrophoneStoppedReason) }
        let wav: Data
        let seconds: Double
        do {
            let samples = try audio.samples ?? AudioDecoder.pcmMono(audio.url, sampleRate: audio.sampleRate)
            seconds = Double(samples.count) / Double(audio.sampleRate)
            guard seconds <= CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: audio.sampleRate) else {
                return await useBackup(reason: DataBoundary.speechRefusalReason(.tooLong, service: service))
            }
            wav = WAVEncoding.pcm16(samples, sampleRate: audio.sampleRate)
        } catch {
            return await useBackup(reason: DataBoundary.speechAudioPreparationReason)
        }
        let sending = HUDState.cloudTranscribing(mode: host.hudTitle, status: DataBoundary.speechSendingLabel(host: destination))
        hud.present(sending)
        let transcribeStart = DispatchTime.now()
        let wait = UploadWait(sending)
        let (replies, continuation) = AsyncStream<UploadResult>.makeStream()
        waiting = wait
        func record(_ fate: SpeechAudio.Fate, reason: String? = nil, textSource: SpeechAudio.TextSource = .none) {
            host.noteSpeechAudio(.init(fate: fate, host: destination, seconds: fate == .notSent ? nil : seconds,
                                       reason: reason, service: service, model: choice.model, textSource: textSource))
        }
        func resolve(_ result: UploadResult) {
            waiting = nil
            wait.chooseBackup = nil
            continuation.yield(result)
            continuation.finish()
        }
        wait.chooseBackup = {
            guard release.isCurrent() else { return }
            record(.mayHaveBeenReceived, reason: DataBoundary.speechChoseLocalReason)
            resolve(.backup)
        }
        let upload = Task { @MainActor in
            defer { continuation.finish() }
            guard release.isCurrent(), !Task.isCancelled else { return }
            let refusal: String?
            if !release.lease.stillWanted() { refusal = DataBoundary.speechMicrophoneStoppedReason }
            else if !host.cloudSpeechEnabled { refusal = DataBoundary.speechRefusalReason(.unavailable, service: service) }
            else if hud.lastPresented != sending { refusal = DataBoundary.speechPromptShowingReason }
            else { refusal = nil }
            if let refusal { record(.notSent, reason: refusal); resolve(.backup); return }

            let offerAt = ContinuousClock.now + (escapeDelayOverride ?? Self.escapeDelay(shape: shape, model: choice.model, wavByteCount: wav.count))
            let offer = Task { @MainActor in
                try? await Task.sleep(until: offerAt)
                guard !Task.isCancelled, release.isCurrent() else { return }
                update(wait, offerBackup: true)
            }
            defer { offer.cancel() }
            record(.mayHaveBeenReceived)
            do {
                let reply = try await uploader.transcribe(
                    wav: wav, connection: connection, model: choice.model, credential: credential,
                    deadline: CloudSpeechUploader.deadline(audioSeconds: seconds), onBodySent: { [weak transcript = self] in
                        Task { @MainActor in
                            guard release.isCurrent() else { return }
                            transcript?.update(wait, status: DataBoundary.speechTranscribingLabel(service: service))
                        }
                    })
                guard waiting === wait, release.isCurrent() else { return }
                let raw = OutputCleanup.strippingBoundaryAnnotation(OutputCleanup.blankingNonSpeechAnnotation(reply))
                let hasText = !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                record(.sent, reason: hasText ? nil : DataBoundary.speechEmptyReplyReason(service: service), textSource: hasText ? .cloud : .none)
                resolve(hasText ? .heard(raw) : .backup)
            } catch {
                guard waiting === wait, release.isCurrent() else { return }
                record(.mayHaveBeenReceived, reason: Self.failureReason(error))
                resolve(.backup)
            }
        }

        let result = await withTaskCancellationHandler {
            var iterator = replies.makeAsyncIterator()
            return await iterator.next()
        } onCancel: {
            upload.cancel()
            continuation.finish()
        }
        upload.cancel()
        wait.chooseBackup = nil
        if waiting === wait { waiting = nil }
        guard release.isCurrent(), let result else { return abandon() }
        guard case .heard(let raw) = result else { return await useBackup() }
        host.recordTranscription(since: transcribeStart)
        await host.startClipboardPrefetch()?.value
        guard release.isCurrent() else { return abandon() }
        host.recordRawFingerprint(.of(raw))
        audio.removeWAV()
        return .heard(raw)
    }

    private func update(_ wait: UploadWait, status: String? = nil, offerBackup: Bool = false) {
        guard waiting === wait, hud.lastPresented == wait.presentation,
              case .cloudTranscribing(let mode, let currentStatus, let offered) = wait.presentation else { return }
        wait.presentation = .cloudTranscribing(mode: mode, status: status ?? currentStatus, offerBackup: offered || offerBackup)
        hud.present(wait.presentation)
    }

    private static func failureReason(_ error: Error) -> String {
        switch (error as? CloudSpeechFailure)?.kind {
        case .http(let status): DataBoundary.speechHTTPFailureReason(status)
        case .timedOut: DataBoundary.speechTimedOutReason
        case .connectionLost: DataBoundary.speechConnectionLostReason
        case .unreachable: DataBoundary.speechUnreachableReason
        case .cancelled: DataBoundary.speechUploadCancelledReason
        case .badResponse, nil: DataBoundary.speechUnexpectedReplyReason
        }
    }
}
