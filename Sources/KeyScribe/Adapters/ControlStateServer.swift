import Darwin
import Foundation
import KeyScribeKit

final class ControlStateServer: @unchecked Sendable {
    enum StartError: Error, Equatable {
        case pathTooLong
        case unsafeDirectory
        case posix(String, Int32)
    }

    static let socketName = "control.sock"
    static let lockName = "control.lock"
    static let defaultMaxClients = 8
    private static let acceptsPerWake = 16
    private static let ownershipRetry = DispatchTimeInterval.milliseconds(250)

    let directory: URL
    var socketURL: URL { directory.appendingPathComponent(Self.socketName) }

    private let peerUID: @Sendable (Int32) -> uid_t?
    private let maxClients: Int
    private let queue = DispatchQueue(label: "com.keyscribe.control-state")
    private var lockFD: Int32 = -1
    private var waiting: DispatchSourceTimer?
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32] = []
    private var recording = false

    init(
        directory: URL, peerUID: @escaping @Sendable (Int32) -> uid_t? = ControlStateServer.peerUID,
        maxClients: Int = ControlStateServer.defaultMaxClients
    ) {
        self.directory = directory
        self.peerUID = peerUID
        self.maxClients = maxClients
    }

    static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    var connectedClientCount: Int { queue.sync { clients.count } }
    var isServing: Bool { queue.sync { acceptSource != nil } }

    func start() throws {
        try queue.sync {
            guard Self.address(socketURL.path) != nil, Self.address(stagingPath) != nil else { throw StartError.pathTooLong }
            try openLock()
            do {
                guard try serveIfOwnerLeft() else { return waitForOwnership() }
            } catch {
                if lockFD >= 0 { close(lockFD) }
                lockFD = -1
                throw error
            }
        }
    }

    func publish(recording: Bool) {
        queue.async { [self] in
            guard self.recording != recording else { return }
            self.recording = recording
            let line = ControlStateEvent.recording(recording).line
            for fd in clients where !write(line, to: fd) { drop(fd) }
        }
    }

    func stop() {
        queue.sync {
            waiting?.cancel()
            waiting = nil
            if let acceptSource {
                acceptSource.cancel()
                if holdsTheLockAtItsPath() { unlink(socketURL.path) }
            }
            acceptSource = nil
            listenFD = -1
            for fd in clients { close(fd) }
            clients = []
            if lockFD >= 0 { close(lockFD) }
            lockFD = -1
        }
    }

    private var stagingPath: String { directory.appendingPathComponent(".new").path }

    private func holdsTheLockAtItsPath() -> Bool {
        var held = stat()
        var named = stat()
        return fstat(lockFD, &held) == 0 && lstat(directory.appendingPathComponent(Self.lockName).path, &named) == 0
            && held.st_dev == named.st_dev && held.st_ino == named.st_ino
    }

    private func openLock() throws {
        try prepareDirectory()
        let fd = open(directory.appendingPathComponent(Self.lockName).path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StartError.posix("lock", errno) }
        lockFD = fd
    }

    private func serveIfOwnerLeft() throws -> Bool {
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw StartError.posix("lock", errno) }
            return false
        }
        guard holdsTheLockAtItsPath() else {
            close(lockFD)
            lockFD = -1
            return false
        }
        do {
            try serve()
        } catch {
            flock(lockFD, LOCK_UN)
            throw error
        }
        return true
    }

    private func waitForOwnership() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.ownershipRetry, repeating: Self.ownershipRetry)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            do {
                if self.lockFD < 0 {
                    guard (try? self.openLock()) != nil else { return }
                }
                guard try self.serveIfOwnerLeft() else { return }
            } catch {
                Log.control.error("control-state socket not started: \(String(describing: error), privacy: .public)")
            }
            self.waiting?.cancel()
            self.waiting = nil
        }
        timer.resume()
        waiting = timer
    }

    private func serve() throws {
        let staging = stagingPath
        guard let stagingAddress = Self.address(staging) else { throw StartError.pathTooLong }
        let fd = try bindStaged(stagingAddress, at: staging)
        guard rename(staging, socketURL.path) == 0 else {
            let error = errno
            close(fd)
            unlink(staging)
            throw StartError.posix("rename", error)
        }
        listenFD = fd
        let accept = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        accept.setEventHandler { [weak self] in self?.acceptWaiting() }
        accept.setCancelHandler { close(fd) }
        accept.resume()
        acceptSource = accept
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        if mkdir(directory.path, 0o700) != 0, errno != EEXIST { throw StartError.posix("mkdir", errno) }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw StartError.unsafeDirectory
        }
        guard info.st_mode & 0o777 != 0o700 else { return }
        let dirFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { throw StartError.unsafeDirectory }
        defer { close(dirFD) }
        guard fchmod(dirFD, 0o700) == 0 else { throw StartError.posix("fchmod", errno) }
    }

    private func bindStaged(_ address: sockaddr_un, at staging: String) throws -> Int32 {
        unlink(staging)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.posix("socket", errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        func fail(_ step: String, _ error: Int32 = errno) -> StartError {
            close(fd)
            unlink(staging)
            return .posix(step, error)
        }
        var address = address
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { throw fail("bind") }
        guard chmod(staging, 0o600) == 0 else { throw fail("chmod") }
        var info = stat()
        guard lstat(staging, &info) == 0 else { throw fail("lstat") }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_mode & 0o777 == 0o600, info.st_uid == getuid() else {
            throw fail("verify", EPERM)
        }
        guard listen(fd, 16) == 0 else { throw fail("listen") }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw fail("fcntl") }
        return fd
    }

    private func acceptWaiting() {
        for _ in 0..<Self.acceptsPerWake {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            admit(fd)
        }
    }

    private func admit(_ fd: Int32) {
        clients.filter(Self.hasHungUp).forEach(drop)
        var on: Int32 = 1
        let flags = fcntl(fd, F_GETFL)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, peerUID(fd) == getuid(), clients.count < maxClients,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
              flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              write(ControlStateEvent.recording(recording).line, to: fd)
        else {
            close(fd)
            return
        }
        clients.append(fd)
    }

    private func drop(_ fd: Int32) {
        clients.removeAll { $0 == fd }
        close(fd)
    }

    private func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            while true {
                let sent = Darwin.send(fd, base, raw.count, MSG_NOSIGNAL | MSG_DONTWAIT)
                if sent < 0, errno == EINTR { continue }
                return sent == raw.count
            }
        }
    }

    private static func hasHungUp(_ fd: Int32) -> Bool {
        var watched = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var ready = poll(&watched, 1, 0)
        while ready < 0, errno == EINTR { ready = poll(&watched, 1, 0) }
        return ready > 0 && watched.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
    }

    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in bytes.withUnsafeBytes { raw.copyMemory(from: $0) } }
        return address
    }
}
