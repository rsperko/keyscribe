import Foundation
import Testing

struct TestScratchTests {
    @Test func everyTemporaryFolderATestAsksForIsInsideTheRunsOwnFolder() {
        #expect(FileManager.default.temporaryDirectory == TestScratch.folder)
        #expect(NSTemporaryDirectory() == TestScratch.folder.path + "/")
        #expect(TestScratch.folder.lastPathComponent == "\(TestScratch.prefix)\(getpid())")
    }
}
