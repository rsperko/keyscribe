import Foundation
import KeyScribeKit

@MainActor
protocol CloudTranscriptHost: OnDeviceTranscriptHost {
    var cloudSpeechChoice: CloudSpeechChoice? { get }
    var cloudSpeechEnabled: Bool { get }
    var cloudSpeechIsRealTake: Bool { get }
    var targetMayHoldSecureText: Bool { get }
    var hudTitle: String { get }
    func cloudSpeechConnection(id: String) -> Connection?
    func permitsCloudSpeech(_ connection: Connection) -> Bool
}

@MainActor
final class CloudTranscript: TranscriptSource {
    weak var host: CloudTranscriptHost?
    private let backup: OnDeviceTranscript
    private let uploader: any CloudSpeechTranscribing
    private let hud: HUDChannel

    init(backup: OnDeviceTranscript, uploader: any CloudSpeechTranscribing, hud: HUDChannel) {
        self.backup = backup
        self.uploader = uploader
        self.hud = hud
    }

    func acquire(_ audio: TakeAudio, modeSettled: Bool, release: TakeRelease) async -> TranscriptOutcome {
        func abandon() -> TranscriptOutcome {
            try? FileManager.default.removeItem(at: audio.url)
            return .abandoned
        }
        func useBackup(modeSettled: Bool = true) async -> TranscriptOutcome {
            guard release.isCurrent() else { return abandon() }
            return await backup.acquire(audio, modeSettled: modeSettled, release: release)
        }

        guard let host else { return abandon() }
        guard release.lease.stillWanted() else { return await useBackup(modeSettled: modeSettled) }
        if !modeSettled { await host.settleModeAndTarget() }
        guard release.lease.stillWanted() else { return await useBackup() }
        let passwordFieldAtRelease = await release.passwordFieldAtRelease.value
        guard release.lease.stillWanted() else { return await useBackup() }
        let choice = host.cloudSpeechChoice
        let connection = choice.flatMap { $0.connection.isEmpty ? nil : host.cloudSpeechConnection(id: $0.connection) }
        var facts = CloudTranscriptionPolicy.Facts(
            available: host.cloudSpeechEnabled, connection: connection, model: choice?.model ?? "",
            permits: connection.map(host.permitsCloudSpeech) ?? false,
            passwordFieldAtPress: host.targetMayHoldSecureText, passwordFieldAtRelease: passwordFieldAtRelease,
            speechConfirmed: audio.reading?.modelUsed == true && audio.reading?.presence == .speech,
            audioSeconds: audio.audioSeconds, sampleRate: audio.sampleRate, online: uploader.isOnline,
            realTake: host.cloudSpeechIsRealTake, credentialReady: true)
        guard CloudTranscriptionPolicy.refusal(facts) == nil, let choice, let connection,
              let seconds = audio.audioSeconds, let destination = CloudSpeechRequest.endpoint(for: connection)?.host
        else { return await useBackup() }

        let credential: String?
        do {
            credential = try await uploader.credential(for: connection)
            facts.credentialReady = CloudSpeechUploader.credentialReady(credential, for: connection)
        } catch {
            credential = nil
            facts.credentialReady = false
        }
        guard CloudTranscriptionPolicy.refusal(facts) == nil, host.cloudSpeechEnabled,
              release.lease.stillWanted() else { return await useBackup() }
        let wav: Data
        do {
            let samples = try audio.samples ?? AudioDecoder.pcmMono(audio.url, sampleRate: audio.sampleRate)
            guard let shape = CloudSpeechModels.shape(for: connection.provider),
                  Double(samples.count) / Double(audio.sampleRate) <= CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: audio.sampleRate)
            else { return await useBackup() }
            wav = WAVEncoding.pcm16(samples, sampleRate: audio.sampleRate)
        } catch {
            return await useBackup()
        }
        guard release.lease.stillWanted() else { return await useBackup() }
        let sending = HUDState.transcribing(mode: host.hudTitle, status: "Sending audio to \(destination)…")
        hud.present(sending)
        let transcribeStart = DispatchTime.now()
        let rawFromService: String
        do {
            guard hud.lastPresented == sending, host.cloudSpeechEnabled else { return await useBackup() }
            guard release.lease.stillWanted() else { return await useBackup() }
            rawFromService = try await uploader.transcribe(
                wav: wav, connection: connection, model: choice.model, credential: credential,
                deadline: CloudSpeechUploader.deadline(audioSeconds: seconds))
        } catch is CancellationError {
            return abandon()
        } catch let failure as CloudSpeechFailure where failure.kind == .cancelled {
            return abandon()
        } catch {
            return await useBackup()
        }
        let raw = OutputCleanup.strippingBoundaryAnnotation(OutputCleanup.blankingNonSpeechAnnotation(rawFromService))
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return await useBackup() }
        guard release.lease.stillWanted() else { return await useBackup() }
        host.recordTranscription(since: transcribeStart)
        await host.startClipboardPrefetch()?.value
        guard release.lease.stillWanted() else { return await useBackup() }
        host.recordRawFingerprint(.of(raw))
        try? FileManager.default.removeItem(at: audio.url)
        return .heard(raw)
    }
}
