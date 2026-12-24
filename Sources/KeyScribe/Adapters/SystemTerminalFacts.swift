import AppKit
import Darwin
import Foundation
import KeyScribeKit

struct SystemTerminalFacts: TerminalFacts {
    var environmentKeys: Set<String>

    func process(_ pid: Int) -> TerminalProcess? {
        guard let info = Self.info(pid) else { return nil }
        let read = Self.arguments(of: pid, keeping: environmentKeys)
        let (executable, arguments, environment) = read ?? ("", [], [:])
        let tty = Self.tty(info.kp_eproc.e_tdev)
        let foreground = tty == nil || (info.kp_eproc.e_pgid == info.kp_eproc.e_tpgid && Int32(info.kp_proc.p_stat) != SSTOP)
        let start = info.kp_proc.p_un.__p_starttime
        return TerminalProcess(
            pid: pid, parent: Int(info.kp_eproc.e_ppid), tty: tty, arguments: arguments,
            environment: environment, executable: executable, app: Self.app(pid), foreground: foreground,
            directory: Self.directory(of: pid), startedAt: ProcessStart.milliseconds(start),
            argumentsReadable: read != nil)
    }

    static func info(_ pid: Int) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    static func parent(of pid: Int) -> Int? {
        info(pid).map { Int($0.kp_eproc.e_ppid) }
    }

    static func allPids() -> [pid_t]? {
        guard let count = listed({ proc_listallpids(nil, 0) }) else { return nil }
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: count * 2)
        guard let filled = listed({ proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)) }) else { return nil }
        return pids.prefix(filled).filter { $0 > 0 }
    }

    struct Own {
        var pid: pid_t
        var parent: Int
        var started: Int?
        var name: String
    }

    static func ownProcesses() -> [Own]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        for _ in 0..<3 {
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return nil }
            size += size / 4 + MemoryLayout<kinfo_proc>.stride * 16
            var entries = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
            if sysctl(&mib, u_int(mib.count), &entries, &size, nil, 0) == 0 {
                return entries.prefix(size / MemoryLayout<kinfo_proc>.stride).filter { $0.kp_proc.p_pid > 0 }.map { info in
                    var command = info.kp_proc.p_comm
                    let name = withUnsafeBytes(of: &command) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
                    return Own(
                        pid: info.kp_proc.p_pid, parent: Int(info.kp_eproc.e_ppid), started: ProcessStart.milliseconds(info.kp_proc.p_un.__p_starttime),
                        name: name)
                }
            }
            guard errno == ENOMEM else { return nil }
        }
        return nil
    }

    static func directory(of pid: Int) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid_t(pid), PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    func processes(named name: String) -> [TerminalProcess]? {
        guard let pids = Self.allPids() else { return nil }
        return pids.filter { Self.name(of: $0) == name }.compactMap { process(Int($0)) }
    }

    static func listed(_ list: () -> Int32) -> Int? {
        errno = 0
        let count = list()
        guard count > 0 || (count == 0 && errno == 0) else { return nil }
        return Int(count)
    }

    func processes(onTTY tty: String) -> [TerminalProcess]? {
        var status = stat()
        guard stat(tty, &status) == 0, (status.st_mode & S_IFMT) == S_IFCHR else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_TTY, Int32(bitPattern: UInt32(status.st_rdev))]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return nil }
        guard size > 0 else { return [] }
        size += size / 2
        var entries = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, u_int(mib.count), &entries, &size, nil, 0) == 0 else { return nil }
        var found: [TerminalProcess] = []
        for entry in entries.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            let pid = entry.kp_proc.p_pid
            if let process = process(Int(pid)) {
                if process.tty == tty { found.append(process) }
            } else if kill(pid, 0) == 0 || errno == EPERM {
                return nil
            }
        }
        return found
    }

    func children(of pid: Int) -> [TerminalProcess]? {
        guard let count = Self.listed({ proc_listchildpids(pid_t(pid), nil, 0) }) else { return nil }
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: count * 2)
        guard let filled = Self.listed({ proc_listchildpids(pid_t(pid), &pids, Int32(pids.count * MemoryLayout<pid_t>.size)) }) else { return nil }
        var found: [TerminalProcess] = []
        for child in pids.prefix(filled) where child > 0 {
            if let process = process(Int(child)) {
                if process.parent == pid { found.append(process) }
            } else if kill(child, 0) == 0 || errno == EPERM {
                return nil
            }
        }
        return found
    }

    func socketOwners(in directory: String) -> [String: Int]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return nil }
        var owners: [String: Int] = [:]
        for name in names {
            if let pid = Self.listener(at: (directory as NSString).appendingPathComponent(name)) { owners[name] = pid }
        }
        return owners
    }

    func listeningSockets(of pid: Int) -> Set<String>? {
        let needed = proc_pidinfo(pid_t(pid), PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return needed == 0 ? [] : nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let filled = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid_t(pid), PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return filled == 0 ? [] : nil }
        var paths: Set<String> = []
        for descriptor in descriptors.prefix(Int(filled) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid_t(pid), descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_UN), Int32(info.psi.soi_options) & SO_ACCEPTCONN != 0
            else { continue }
            let path = withUnsafeBytes(of: info.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !path.isEmpty { paths.insert(path) }
        }
        return paths
    }

    private static func listener(at path: String) -> Int? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return nil }
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return nil }
        return Int(pid)
    }

    var homeDirectory: String? { NSHomeDirectory() }

    func request(socket path: String, line: String) -> String? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return nil }
        let out = Array((line + "\n").utf8)
        guard out.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == out.count else { return nil }
        var reply: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !reply.contains(UInt8(ascii: "\n")), reply.count < 65536 {
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            reply += chunk.prefix(count)
        }
        guard let end = reply.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        return String(decoding: reply[..<end], as: UTF8.self)
    }

    static func title(_ title: String, shows code: String) -> Bool {
        (title as NSString).range(of: code, options: .literal).location != NSNotFound
    }

    func windowTitle(appPid: Int) -> String? {
        guard let app = AXApplication.element(pid_t(appPid)) else { return nil }
        AXUIElementSetMessagingTimeout(app, 0.1)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let window = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.1)
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }

    func waitForWindowTitle(appPid: Int, containing text: String, within limit: Duration) -> Bool? {
        let deadline = ContinuousClock.now + limit
        var read = false
        while true {
            if let title = windowTitle(appPid: appPid) {
                read = true
                if Self.title(title, shows: text) { return true }
            }
            guard ContinuousClock.now < deadline else { break }
            usleep(10_000)
        }
        return read ? false : nil
    }

    static let commandEnvironment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }

    func run(_ argv: [String]) -> (status: Int32, output: String) {
        let (status, output) = ToolCLI.run(argv, timeout: 3, environment: Self.commandEnvironment)
        return (status, output)
    }

    static func name(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    private static func tty(_ device: dev_t) -> String? {
        guard device != -1, device != 0, let name = devname(device, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    private static func app(_ pid: Int) -> String? {
        guard let app = NSRunningApplication(processIdentifier: pid_t(pid)), app.activationPolicy == .regular else { return nil }
        return app.bundleIdentifier
    }

    static func arguments(
        of pid: Int, keeping keys: Set<String>
    ) -> (executable: String, arguments: [String], environment: [String: String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, Int32(pid)]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }
        return parse(procargs: Array(buffer.prefix(size)), keeping: keys)
    }

    static func parse(
        procargs buffer: [UInt8], keeping keys: Set<String>
    ) -> (executable: String, arguments: [String], environment: [String: String])? {
        guard buffer.count > MemoryLayout<Int32>.size else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var index = MemoryLayout<Int32>.size
        func skipPadding() { while index < buffer.count, buffer[index] == 0 { index += 1 } }
        func string() -> String? {
            guard index < buffer.count else { return nil }
            let end = buffer[index...].firstIndex(of: 0) ?? buffer.count
            defer { index = end + 1 }
            return String(decoding: buffer[index..<end], as: UTF8.self)
        }
        guard let executable = string() else { return nil }
        skipPadding()
        var arguments: [String] = []
        while arguments.count < argc, let argument = string() {
            arguments.append(argument)
        }
        while arguments.last?.isEmpty == true { arguments.removeLast() }
        skipPadding()
        var environment: [String: String] = [:]
        while let entry = string(), !entry.isEmpty {
            guard let equals = entry.firstIndex(of: "="), keys.contains(String(entry[..<equals])) else { continue }
            environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return (executable, arguments, environment)
    }
}
