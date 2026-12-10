import Darwin
import Foundation
import KeyScribeKit
import Testing
@testable import KeyScribeApp

@Suite(.serialized)
struct ControlStateServerTests {
    private static let idle = #"{"protocol":1,"event":"recording","recording":false}"#
    private static let live = #"{"protocol":1,"event":"recording","recording":true}"#

    enum Read: Equatable {
        case line(String)
        case closed
        case silent
        case failed(Int32)
    }

    final class Client: @unchecked Sendable {
        let fd: Int32
        private var pending = Data()

        init(fd: Int32) { self.fd = fd }

        func next() -> Read {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                if let newline = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending = Data(pending[(newline + 1)...])
                    return .line(line)
                }
                let n = read(fd, &buffer, buffer.count)
                if n == 0 { return .closed }
                if n < 0 { return errno == EAGAIN || errno == EWOULDBLOCK ? .silent : .failed(errno) }
                pending.append(contentsOf: buffer[0..<n])
            }
        }

        func send(_ text: String) -> Int {
            text.withCString { Darwin.send(fd, $0, strlen($0), MSG_DONTWAIT) }
        }

        func close() { Darwin.close(fd) }
    }

    private func directory(named name: String? = nil) -> URL {
        URL(fileURLWithPath: "/tmp/\(name ?? "ks-ctl-\(UUID().uuidString.prefix(8))")", isDirectory: true)
    }

    private func remove(_ dir: URL) { try? FileManager.default.removeItem(at: dir) }

    private func socketPath(_ dir: URL) -> String { dir.appendingPathComponent("control.sock").path }

    private func makeServer(
        in dir: URL? = nil, peerUID: @escaping @Sendable (Int32) -> uid_t? = ControlStateServer.peerUID
    ) throws -> (ControlStateServer, URL) {
        let dir = dir ?? directory()
        let server = ControlStateServer(directory: dir, peerUID: peerUID)
        try server.start()
        return (server, dir)
    }

    private func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Thread { continuation.resume(with: Result { try work() }) }.start()
        }
    }

    private static func address(_ path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in path.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) } }
        return addr
    }

    private func connectClient(_ dir: URL, readTimeout: Int = 60) throws -> Client {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = Self.address(socketPath(dir))
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: readTimeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return Client(fd: fd)
    }

    private func admittedClient(_ dir: URL) async throws -> Client? {
        var admitted: Client?
        await waitFor {
            guard let client = try? connectClient(dir) else { return true }
            let greeting = try? await next(client)
            guard greeting == .closed else {
                if greeting == .line(Self.idle) { admitted = client } else { client.close() }
                return true
            }
            client.close()
            return false
        }
        return admitted
    }

    private func next(_ client: Client) async throws -> Read {
        try await blocking { client.next() }
    }

    private func mode(_ path: String) -> mode_t {
        var info = stat()
        lstat(path, &info)
        return info.st_mode & 0o777
    }

    private func bindAndAbandon(_ path: String) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = Self.address(path)
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(fd)
    }

    @Test func aClientGetsTheCurrentStateAtConnectAndOneLinePerChangeInOrder() async throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        let client = try connectClient(dir)
        defer { client.close() }

        #expect(try await next(client) == .line(Self.idle))
        server.publish(recording: true)
        server.publish(recording: true)
        server.publish(recording: false)
        server.publish(recording: false)
        server.publish(recording: true)
        #expect(try await next(client) == .line(Self.live))
        #expect(try await next(client) == .line(Self.idle))
        #expect(try await next(client) == .line(Self.live))

        let late = try connectClient(dir)
        defer { late.close() }
        #expect(try await next(late) == .line(Self.live))
    }

    @Test func aClientThatClosesStopsNeitherTheOthersNorTheApp() async throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        let leaving = try connectClient(dir)
        let staying = try connectClient(dir)
        defer { staying.close() }
        #expect(try await next(leaving) == .line(Self.idle))
        #expect(try await next(staying) == .line(Self.idle))

        leaving.close()
        for _ in 0..<20 {
            server.publish(recording: true)
            server.publish(recording: false)
        }
        for _ in 0..<20 {
            try #require(try await next(staying) == .line(Self.live))
            try #require(try await next(staying) == .line(Self.idle))
        }
        #expect(await waitFor { server.connectedClientCount == 1 })
    }

    @Test func aClientThatNeverReadsIsDroppedWhileAReaderGetsEveryLine() async throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        let reader = try connectClient(dir)
        defer { reader.close() }
        let staller = try connectClient(dir)
        defer { staller.close() }
        #expect(try await next(reader) == .line(Self.idle))
        #expect(await waitFor { server.connectedClientCount == 2 })

        var recording = false
        var batches = 0
        while server.connectedClientCount == 2 {
            batches += 1
            try #require(batches < 2000, "the staller was never dropped")
            for _ in 0..<20 {
                recording.toggle()
                server.publish(recording: recording)
            }
            var expected = recording
            for _ in 0..<20 {
                expected.toggle()
                try #require(try await next(reader) == .line(expected ? Self.live : Self.idle))
            }
        }
        #expect(server.connectedClientCount == 1)

        var stalled: [String] = []
        var last = Read.silent
        while true {
            last = try await next(staller)
            guard case .line(let line) = last else { break }
            stalled.append(line)
        }
        #expect(last == .closed)
        #expect(stalled.first == Self.idle)
        #expect(stalled.count < batches * 20 + 1)
        for (index, line) in stalled.enumerated() {
            #expect(line == (index.isMultiple(of: 2) ? Self.idle : Self.live))
        }
    }

    @Test func theNinthClientIsClosedAndASlotFreesWhenOneLeaves() async throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        var clients: [Client] = []
        defer { clients.forEach { $0.close() } }
        for _ in 0..<8 {
            let client = try connectClient(dir)
            clients.append(client)
            #expect(try await next(client) == .line(Self.idle))
        }

        let ninth = try connectClient(dir)
        defer { ninth.close() }
        #expect(try await next(ninth) == .closed)
        #expect(server.connectedClientCount == 8)

        clients.removeFirst().close()
        let replacement = try await admittedClient(dir)
        defer { replacement?.close() }
        #expect(replacement != nil)
        #expect(server.connectedClientCount == 8)
    }

    @Test func whatAClientSendsIsIgnored() async throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        let talker = try connectClient(dir)
        defer { talker.close() }
        #expect(try await next(talker) == .line(Self.idle))

        for text in ["toggle\n", #"{"recording":true}"# + "\n", String(repeating: "junk", count: 1024)] {
            #expect(talker.send(text) > 0)
        }
        let listener = try connectClient(dir)
        defer { listener.close() }
        #expect(try await next(listener) == .line(Self.idle))

        server.publish(recording: true)
        #expect(try await next(talker) == .line(Self.live))
        #expect(try await next(listener) == .line(Self.live))
    }

    @Test func theSocketIsOwnerOnlyInsideAnOwnerOnlyFolder() throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        #expect(mode(dir.path) == 0o700)
        #expect(mode(socketPath(dir)) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".new").path))
    }

    @Test func aLooseFolderTheUserOwnsIsTightened() throws {
        let dir = directory()
        defer { remove(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let (server, _) = try makeServer(in: dir)
        defer { server.stop() }
        #expect(mode(dir.path) == 0o700)
    }

    @Test func aFolderThatIsASymlinkOrNotAFolderIsRefused() throws {
        let target = directory()
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: target) }
        let link = directory()
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { unlink(link.path) }
        #expect(throws: ControlStateServer.StartError.unsafeDirectory) { try ControlStateServer(directory: link).start() }
        #expect(!FileManager.default.fileExists(atPath: socketPath(target)))

        let file = directory()
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { unlink(file.path) }
        #expect(throws: ControlStateServer.StartError.unsafeDirectory) { try ControlStateServer(directory: file).start() }
    }

    @Test func aStaleSocketIsReplaced() async throws {
        let dir = directory()
        defer { remove(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        bindAndAbandon(socketPath(dir))
        #expect(FileManager.default.fileExists(atPath: socketPath(dir)))

        let (server, _) = try makeServer(in: dir)
        defer { server.stop() }
        let client = try connectClient(dir)
        defer { client.close() }
        #expect(try await next(client) == .line(Self.idle))
    }

    @Test func aSecondCopyWaitsForTheFirstAndTakesOverWhenItQuits() async throws {
        let (first, dir) = try makeServer()
        defer { first.stop(); remove(dir) }
        let early = try connectClient(dir)
        defer { early.close() }
        #expect(try await next(early) == .line(Self.idle))

        let second = ControlStateServer(directory: dir)
        try second.start()
        defer { second.stop() }
        #expect(!second.isServing)
        second.publish(recording: true)
        let meanwhile = try connectClient(dir)
        defer { meanwhile.close() }
        #expect(try await next(meanwhile) == .line(Self.idle))

        first.stop()
        #expect(try await next(early) == .closed)
        #expect(await waitFor { second.isServing })
        let late = try connectClient(dir)
        defer { late.close() }
        #expect(try await next(late) == .line(Self.live))
    }

    private func holdPathLock(_ dir: URL) throws -> Int32 {
        let fd = open(dir.appendingPathComponent(ControlStateServer.lockName).path, O_RDWR | O_CREAT, 0o600)
        try #require(fd >= 0)
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        return fd
    }

    private func inode(_ path: String) -> ino_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : nil
    }

    @Test func aServerLeavesTheHoldersSocketAloneUntilTheLockIsFreedThenServes() async throws {
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { remove(dir) }
        let held = try holdPathLock(dir)
        bindAndAbandon(socketPath(dir))
        let holders = inode(socketPath(dir))

        let server = ControlStateServer(directory: dir)
        try server.start()
        defer { server.stop() }
        #expect(!(await waitFor(within: .milliseconds(500)) { server.isServing }))
        #expect(inode(socketPath(dir)) == holders)

        close(held)
        #expect(await waitFor { server.isServing })
        #expect(inode(socketPath(dir)) != holders)
        let client = try connectClient(dir)
        defer { client.close() }
        #expect(try await next(client) == .line(Self.idle))
    }

    @Test func aWaitingServersStopLeavesTheOwnerServing() async throws {
        let (first, dir) = try makeServer()
        defer { first.stop(); remove(dir) }
        let second = ControlStateServer(directory: dir)
        try second.start()
        second.stop()

        let client = try connectClient(dir)
        defer { client.close() }
        #expect(try await next(client) == .line(Self.idle))
        first.stop()
        #expect(!(await waitFor(within: .milliseconds(500)) { FileManager.default.fileExists(atPath: socketPath(dir)) }))
    }

    @Test func aClientThatOnlyStopsSendingKeepsItsSubscription() async throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        let listener = try connectClient(dir)
        defer { listener.close() }
        #expect(try await next(listener) == .line(Self.idle))
        #expect(shutdown(listener.fd, SHUT_WR) == 0)

        let other = try connectClient(dir)
        defer { other.close() }
        #expect(try await next(other) == .line(Self.idle))
        server.publish(recording: true)
        #expect(try await next(listener) == .line(Self.live))
        #expect(server.connectedClientCount == 2)
    }

    @Test func aClientThatSentBytesAndLeftFreesItsSlotForTheNextConnection() async throws {
        let (server, dir) = try makeServer()
        defer { server.stop(); remove(dir) }
        var clients: [Client] = []
        defer { clients.forEach { $0.close() } }
        for _ in 0..<8 {
            let client = try connectClient(dir)
            clients.append(client)
            #expect(try await next(client) == .line(Self.idle))
        }
        let leaving = clients.removeFirst()
        #expect(leaving.send("toggle\n") > 0)
        leaving.close()

        let newcomer = try await admittedClient(dir)
        defer { newcomer?.close() }
        #expect(newcomer != nil)
    }

    @Test func aConnectionFromAnotherUserIsRejected() async throws {
        let (server, dir) = try makeServer(peerUID: { _ in getuid() + 1 })
        defer { server.stop(); remove(dir) }
        let stranger = try connectClient(dir)
        defer { stranger.close() }
        #expect(try await next(stranger) == .closed)
        #expect(server.connectedClientCount == 0)
    }

    @Test func theLongestPathASocketTakesIsServed() async throws {
        let limit = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1
        let base = "/tmp/ks-ctl-\(UUID().uuidString.prefix(8))-"
        let padding = limit - base.count - "/\(ControlStateServer.socketName)".count
        let dir = directory(named: String(base.dropFirst("/tmp/".count)) + String(repeating: "x", count: padding))
        #expect(socketPath(dir).utf8.count == limit)
        let (server, _) = try makeServer(in: dir)
        defer { server.stop(); remove(dir) }
        let client = try connectClient(dir)
        defer { client.close() }
        #expect(try await next(client) == .line(Self.idle))
    }

    @Test func aPathTooLongForASocketIsRefusedAndLeavesNothingBehind() throws {
        let dir = directory(named: "ks-ctl-" + String(repeating: "x", count: 100))
        #expect(throws: ControlStateServer.StartError.pathTooLong) { try ControlStateServer(directory: dir).start() }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func anOwnerWhoseFolderWasErasedLeavesTheNextOwnersSocketOnQuit() async throws {
        let (erased, dir) = try makeServer()
        defer { erased.stop(); remove(dir) }
        remove(dir)

        let (successor, _) = try makeServer(in: dir)
        defer { successor.stop() }
        #expect(successor.isServing)
        erased.stop()

        #expect(FileManager.default.fileExists(atPath: socketPath(dir)))
        let client = try connectClient(dir)
        defer { client.close() }
        #expect(try await next(client) == .line(Self.idle))
    }

    @Test func aWaitingCopyNeverServesOnALockFileThatWasErased() async throws {
        let (owner, dir) = try makeServer()
        defer { owner.stop(); remove(dir) }
        let waiter = ControlStateServer(directory: dir)
        try waiter.start()
        defer { waiter.stop() }
        #expect(!waiter.isServing)

        remove(dir)
        let (successor, _) = try makeServer(in: dir)
        defer { successor.stop() }
        successor.publish(recording: true)
        let successors = inode(socketPath(dir))
        owner.stop()

        #expect(!(await waitFor(within: .seconds(1)) { waiter.isServing }))
        #expect(inode(socketPath(dir)) == successors)
        let client = try connectClient(dir)
        defer { client.close() }
        #expect(try await next(client) == .line(Self.live))

        successor.stop()
        #expect(await waitFor { waiter.isServing })
        let afterTakeover = try connectClient(dir)
        defer { afterTakeover.close() }
        #expect(try await next(afterTakeover) == .line(Self.idle))
    }

    @Test func aWaitingCopyKeepsWaitingThroughAFolderItCannotUseYet() async throws {
        let (owner, dir) = try makeServer()
        defer { owner.stop(); remove(dir) }
        let waiter = ControlStateServer(directory: dir)
        try waiter.start()
        defer { waiter.stop() }

        remove(dir)
        #expect(FileManager.default.createFile(atPath: dir.path, contents: Data()))
        owner.stop()
        #expect(!(await waitFor(within: .seconds(1)) { waiter.isServing }))

        remove(dir)
        #expect(await waitFor { waiter.isServing })
        let client = try connectClient(dir)
        defer { client.close() }
        #expect(try await next(client) == .line(Self.idle))
    }

    @Test func stopRemovesTheSocketAndTheNextServerServesAtOnce() throws {
        let (server, dir) = try makeServer()
        defer { remove(dir) }
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: socketPath(dir)))

        let (second, _) = try makeServer(in: dir)
        defer { second.stop() }
        #expect(second.isServing)
        #expect(FileManager.default.fileExists(atPath: socketPath(dir)))
    }
}
