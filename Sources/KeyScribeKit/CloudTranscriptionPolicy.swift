public enum CloudTranscriptionPolicy {
    public struct Facts: Equatable, Sendable {
        public var available: Bool
        public var connection: Connection?
        public var model: String
        public var permits: Bool
        public var passwordFieldAtPress: Bool
        public var passwordFieldAtRelease: Bool
        public var speechConfirmed: Bool
        public var audioSeconds: Double?
        public var sampleRate: Int
        public var online: Bool
        public var realTake: Bool
        public var credentialReady: Bool

        public init(
            available: Bool, connection: Connection?, model: String, permits: Bool,
            passwordFieldAtPress: Bool, passwordFieldAtRelease: Bool, speechConfirmed: Bool,
            audioSeconds: Double?, sampleRate: Int, online: Bool, realTake: Bool, credentialReady: Bool
        ) {
            self.available = available
            self.connection = connection
            self.model = model
            self.permits = permits
            self.passwordFieldAtPress = passwordFieldAtPress
            self.passwordFieldAtRelease = passwordFieldAtRelease
            self.speechConfirmed = speechConfirmed
            self.audioSeconds = audioSeconds
            self.sampleRate = sampleRate
            self.online = online
            self.realTake = realTake
            self.credentialReady = credentialReady
        }
    }

    public enum Refusal: String, Equatable, Sendable, CaseIterable {
        case unavailable, noConnection, notPermitted, connectionIssue, modelNotOffered, passwordField,
             speechNotConfirmed, tooLong, offline, notARealTake, noCredential
    }

    public static func refusal(_ facts: Facts) -> Refusal? {
        guard facts.available else { return .unavailable }
        guard let connection = facts.connection else { return .noConnection }
        guard facts.permits else { return .notPermitted }
        guard connection.speechConfigIssue(permits: { _ in true }) == nil,
              let shape = CloudSpeechModels.shape(for: connection.provider) else { return .connectionIssue }
        guard CloudSpeechModels.isOffered(facts.model, for: connection.provider) else { return .modelNotOffered }
        guard !facts.passwordFieldAtPress, !facts.passwordFieldAtRelease else { return .passwordField }
        guard facts.speechConfirmed else { return .speechNotConfirmed }
        guard facts.sampleRate > 0, let seconds = facts.audioSeconds, seconds >= 0,
              seconds <= CloudSpeechRequest.maxAudioSeconds(shape: shape, sampleRate: facts.sampleRate) else { return .tooLong }
        guard facts.online else { return .offline }
        guard facts.realTake else { return .notARealTake }
        guard facts.credentialReady else { return .noCredential }
        return nil
    }
}
