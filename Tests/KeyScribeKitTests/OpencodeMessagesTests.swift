import Foundation
import KeyScribeKit
import Testing

struct OpencodeMessagesTests {
    @Test(arguments: [
        (#"{"data":[]}"#, true),
        (#"{"data":[{"type":"idle","time":{"created":99}}]}"#, true),
        (#"{"data":[{"type":"idle","time":{"created":100}}]}"#, true),
        (#"{"data":[{"type":"idle","time":{"created":101}}]}"#, false),
        (#"{"data":[{"type":"idle"}]}"#, false),
        (#"{"data":[{"type":"assistant","time":{"created":99}}]}"#, false),
        (#"{"data":null}"#, false),
    ])
    func idleReadsKeepTheTurnOnlyWhenTheyRuleOutAnEnd(page: String, stillRunning: Bool) {
        #expect(OpencodeMessages.stillRunning(Data(page.utf8), since: 100) == stillRunning)
    }

    @Test func ourOwnMessageIsFoundByItsId() {
        let found = Data(#"{"data":{"id":"msg_keyscribe1","type":"user","text":"do it"}}"#.utf8)
        #expect(OpencodeMessages.isMessage(found, id: "msg_keyscribe1"))
        #expect(!OpencodeMessages.isMessage(Data(#"{"_tag":"MessageNotFoundError"}"#.utf8), id: "msg_keyscribe1"))
        #expect(!OpencodeMessages.isMessage(found, id: "msg_other"))
    }

    @Test func aRequestBecomesAMessageIdOpencodeAccepts() {
        #expect(OpencodeMessages.messageId(request: "2F6A-77") == "msg_keyscribe_2F6A-77")
        #expect(OpencodeMessages.messageId(request: "a b/c") == "msg_keyscribe_abc")
    }
}
