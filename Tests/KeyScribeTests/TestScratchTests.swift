import Foundation
import Testing

struct AppTestScratchTests {
    @Test func everyTemporaryFolderATestAsksForIsInsideTheRunsOwnFolder() {
        #expect(FileManager.default.temporaryDirectory == TestScratch.folder)
        #expect(NSTemporaryDirectory() == TestScratch.folder.path + "/")
        #expect(TestScratch.folder.lastPathComponent == "\(TestScratch.prefix)\(getpid())")
    }
}
