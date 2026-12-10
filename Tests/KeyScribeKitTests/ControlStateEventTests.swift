import Foundation
import Testing
@testable import KeyScribeKit

struct ControlStateEventTests {
    @Test func aRecordingEventIsOneJSONLineWithTheProtocolAndEventName() {
        #expect(String(decoding: ControlStateEvent.recording(true).line, as: UTF8.self)
            == "{\"protocol\":1,\"event\":\"recording\",\"recording\":true}\n")
        #expect(String(decoding: ControlStateEvent.recording(false).line, as: UTF8.self)
            == "{\"protocol\":1,\"event\":\"recording\",\"recording\":false}\n")
    }

    @Test func eventsOfOneKindShareAName() {
        #expect(ControlStateEvent.recording(true).name == ControlStateEvent.recording(false).name)
    }

    @Test func everyLineParsesAsAJSONObjectCarryingItsEventName() throws {
        for event in [ControlStateEvent.recording(true), .recording(false)] {
            let body = event.line.dropLast()
            let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(object["protocol"] as? Int == ControlStateEvent.protocolVersion)
            #expect(object["event"] as? String == event.name)
        }
    }
}
