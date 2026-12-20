import Foundation
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

@MainActor
struct VoiceCommandNoticeTests {
    @Test func acknowledgmentsPersistIndependentlyForEachConfiguration() {
        let defaults = ScratchDefaults.make()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notices = VoiceCommandNotices(supportDir: dir, defaults: defaults)
        #expect(notices.needsAcknowledgment(.apps))
        #expect(notices.needsAcknowledgment(.scripts))

        notices.acknowledge(.apps)

        let reopened = VoiceCommandNotices(supportDir: dir, defaults: defaults)
        #expect(!reopened.needsAcknowledgment(.apps))
        #expect(reopened.needsAcknowledgment(.scripts))
        let other = VoiceCommandNotices(supportDir: dir.appendingPathComponent("other"), defaults: defaults)
        #expect(other.needsAcknowledgment(.apps))
    }

    @Test func resettingConfigurationRestoresBothNotices() {
        let defaults = ScratchDefaults.make()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notices = VoiceCommandNotices(supportDir: dir, defaults: defaults)
        notices.acknowledge(.apps)
        notices.acknowledge(.scripts)

        ResetTool(supportDir: dir, defaults: defaults).run(.config)

        #expect(notices.needsAcknowledgment(.apps))
        #expect(notices.needsAcknowledgment(.scripts))
    }
}
