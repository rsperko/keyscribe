import AppKit
import KeyScribeKit
import os
import Testing
@testable import KeyScribeApp

private final class BundleMarker {}

final class SlowPasteboardSource: @unchecked Sendable {
    static let slowType = NSPasteboard.PasteboardType("com.keyscribe.test.slow")
    private let process = Process()
    private let release = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-slow-\(UUID().uuidString)")
    private let exited = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var lines: [String] = []

    @MainActor init(on pb: NSPasteboard, delay: Double, slowText: Bool = false, textOnly: Bool = false) async throws {
        let eager = textOnly ? "" : "item.setStringForType($('eager'), 'com.keyscribe.test.eager');"
        let text = slowText
            ? "\(eager) item.setDataProviderForTypes(provider, $(['public.utf8-plain-text']));"
            : "item.setStringForType($('plain fallback'), 'public.utf8-plain-text'); item.setDataProviderForTypes(provider, $(['com.keyscribe.test.slow']));"
        let script = """
        ObjC.import('AppKit');
        function say(line) { $.NSFileHandle.fileHandleWithStandardOutput.writeData($(line + '\\n').dataUsingEncoding(4)); }
        function released(argv) { return $.NSFileManager.defaultManager.fileExistsAtPath(argv[1]); }
        function run(argv) {
          ObjC.registerSubclass({
            name: 'KeyScribeTestSlowProvider', protocols: ['NSPasteboardItemDataProvider'],
            methods: { 'pasteboard:item:provideDataForType:': { types: ['void', ['id', 'id', 'id']],
              implementation: function (pb, item, type) {
                say('rendering');
                const end = Date.now() + \(delay) * 1000;
                while (Date.now() < end && !released(argv)) { $.NSThread.sleepForTimeInterval(0.05); }
                item.setDataForType($('slow bytes').dataUsingEncoding(4), type);
              } } }
          });
          const pb = $.NSPasteboard.pasteboardWithName(argv[0]);
          pb.clearContents;
          const item = $.NSPasteboardItem.alloc.init;
          const provider = $.KeyScribeTestSlowProvider.alloc.init;
          \(text)
          pb.writeObjects($([item]));
          say('ready');
          const end = Date.now() + 60000;
          while (Date.now() < end && !released(argv)) {
            if (!$.NSRunLoop.currentRunLoop.runModeBeforeDate($.NSDefaultRunLoopMode, $.NSDate.dateWithTimeIntervalSinceNow(0.05))) {
              $.NSThread.sleepForTimeInterval(0.05);
            }
          }
          $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.05));
        }
        """
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script, pb.name.rawValue, release.path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [exited] _ in exited.signal() }
        try process.run()
        let reader = out.fileHandleForReading
        DispatchQueue.global().async { [self] in
            while case let chunk = reader.availableData, !chunk.isEmpty {
                let said = String(decoding: chunk, as: UTF8.self).split(separator: "\n").map(String.init)
                lock.withLock { lines += said }
            }
        }
        try await until("ready")
    }

    func said(_ line: String) -> Bool { lock.withLock { lines.contains(line) } }

    func until(_ line: String) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !said(line) {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func stop() {
        FileManager.default.createFile(atPath: release.path, contents: nil)
        if exited.wait(timeout: .now() + 10) == .timedOut {
            process.terminate()
            exited.wait()
        }
        exited.signal()
        try? FileManager.default.removeItem(at: release)
    }
}

@MainActor
struct PasteboardReaderTests {
    nonisolated static func image(megabytes: Int) async -> Data {
        await Task.detached {
            var data = Data(count: megabytes * 1024 * 1024)
            data.withUnsafeMutableBytes { bytes in
                for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31) }
            }
            return data
        }.value
    }

    static let helper = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("KeyScribe")

    private func read(_ pb: NSPasteboard, within seconds: Double = UnhurriedClipboard.limitSeconds) async -> TextInserter.PasteboardSnapshot? {
        await TextInserter.PasteboardSnapshot.read(
            from: pb, deadline: .now.advanced(by: .seconds(seconds)), helper: Self.helper)
    }

    private func pasteboard(_ fill: (NSPasteboard) -> Void = { $0.clearContents() }) -> NSPasteboard {
        let pb = NSPasteboard.withUniqueName()
        fill(pb)
        return pb
    }

    private func restored(_ snapshot: TextInserter.PasteboardSnapshot?, to pb: NSPasteboard) {
        pb.clearContents()
        pb.setString("scratch", forType: .string)
        snapshot?.restore(to: pb)
    }

    @Test func theHelperIsBuiltBesideTheTests() {
        #expect(FileManager.default.isExecutableFile(atPath: Self.helper.path))
    }

    @Test func aRichClipboardIsReadInTheChildWithEveryFlavor() async {
        let binaryType = NSPasteboard.PasteboardType("com.keyscribe.test.binary")
        let pb = pasteboard {
            let item = NSPasteboardItem()
            item.setString("the user's note", forType: .string)
            item.setData(Data([0xDE, 0xAD, 0xBE, 0xEF]), forType: binaryType)
            $0.clearContents()
            $0.writeObjects([item])
        }
        defer { pb.releaseGlobally() }
        let before = pb.changeCount

        let snapshot = await read(pb)
        restored(snapshot, to: pb)

        #expect(snapshot?.readInChild == true)
        #expect(snapshot?.loss == nil)
        #expect(snapshot?.changeCount == before)
        #expect(pb.string(forType: .string) == "the user's note")
        #expect(pb.data(forType: binaryType) == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    @Test func aSlowPlainTextOnlyClipboardIsReadInTheChildToo() async throws {
        let pb = pasteboard()
        defer { pb.releaseGlobally() }
        let source = try await SlowPasteboardSource(on: pb, delay: 30, slowText: true, textOnly: true)
        defer { source.stop() }

        let snapshot = await read(pb, within: 8)

        #expect(snapshot == nil)
    }

    @Test(arguments: [nil, "a caption"])
    func aLargeImageIsRestoredWhole(text: String?) async {
        let image = await Self.image(megabytes: 26)
        let pb = pasteboard {
            let item = NSPasteboardItem()
            item.setData(image, forType: .tiff)
            if let text { item.setString(text, forType: .string) }
            $0.clearContents()
            $0.writeObjects([item])
        }
        defer { pb.releaseGlobally() }

        let snapshot = await read(pb)
        restored(snapshot, to: pb)

        #expect(snapshot?.readInChild == true)
        #expect(pb.data(forType: .tiff) == image)
        #expect(pb.string(forType: .string) == text)
    }

    @Test func aLargeImageReadInThisProcessIsRestoredWhole() async {
        let image = await Self.image(megabytes: 9)
        let pb = pasteboard {
            let item = NSPasteboardItem()
            item.setData(image, forType: .tiff)
            $0.clearContents()
            $0.writeObjects([item])
        }
        defer { pb.releaseGlobally() }

        let snapshot = await TextInserter.PasteboardSnapshot.$renderBudgetSeconds.withValue(30) {
            await TextInserter.PasteboardSnapshot.read(
                from: pb, deadline: .now.advanced(by: .seconds(30)), helper: URL(fileURLWithPath: "/nonexistent/KeyScribe"))
        }
        restored(snapshot, to: pb)

        #expect(snapshot?.readInChild == false)
        #expect(snapshot?.loss == nil)
        #expect(pb.data(forType: .tiff) == image)
    }

    @Test(arguments: [nil, "a caption"])
    func aReadInThisProcessOutOfTimeSaysWhatItCouldNotKeep(text: String?) {
        let pb = pasteboard {
            let item = NSPasteboardItem()
            item.setData(Data([1, 2, 3]), forType: .tiff)
            if let text { item.setString(text, forType: .string) }
            $0.clearContents()
            $0.writeObjects([item])
        }
        defer { pb.releaseGlobally() }

        let snapshot = TextInserter.PasteboardSnapshot.capture(from: pb, renderDeadline: .now)

        #expect(snapshot.loss == (text == nil ? .cleared : .textOnly))
        #expect(snapshot.stamped(snapshot.changeCount).loss == nil)
    }

    @Test func aSlowImageInAnotherAppIsRenderedForTheChild() async throws {
        let pb = pasteboard()
        defer { pb.releaseGlobally() }
        let source = try await SlowPasteboardSource(on: pb, delay: 1)
        defer { source.stop() }

        let snapshot = await read(pb, within: 30)
        restored(snapshot, to: pb)

        #expect(snapshot?.readInChild == true)
        #expect(pb.data(forType: SlowPasteboardSource.slowType) == Data("slow bytes".utf8))
        #expect(pb.string(forType: .string) == "plain fallback")
    }

    @Test func aSourceSlowerThanTheDeadlineKeepsOnlyItsPlainText() async throws {
        let pb = pasteboard()
        defer { pb.releaseGlobally() }
        let source = try await SlowPasteboardSource(on: pb, delay: 600)
        defer { source.stop() }

        let outcome = await finishes { await self.read(pb, within: 8) }
        let snapshot = try #require(outcome, "Pasteboard read waited for the slow source")
        restored(snapshot, to: pb)

        #expect(snapshot?.loss == .textOnly)
        #expect(pb.string(forType: .string) == "plain fallback")
        #expect(pb.data(forType: SlowPasteboardSource.slowType) == nil)
    }

    @Test func aSlowPlainTextGivesNothingToRestore() async throws {
        let pb = pasteboard()
        defer { pb.releaseGlobally() }
        let source = try await SlowPasteboardSource(on: pb, delay: 600, slowText: true)
        defer { source.stop() }

        let outcome = await finishes { await self.read(pb, within: 8) }
        let snapshot = try #require(outcome, "Pasteboard read waited for the slow text")
        #expect(snapshot == nil)
    }

    @Test(arguments: [true, false])
    func aSpentDeadlineReadsNothing(withHelper: Bool) async {
        let pb = pasteboard {
            $0.clearContents()
            $0.setString("keepme", forType: .string)
        }
        defer { pb.releaseGlobally() }

        let snapshot = await TextInserter.PasteboardSnapshot.read(from: pb, deadline: .now, helper: withHelper ? Self.helper : nil)

        #expect(snapshot == nil)
    }

    @Test(.unhurriedClipboard) func aHelperThatCannotStartReadsInThisProcess() async {
        let binaryType = NSPasteboard.PasteboardType("com.keyscribe.test.binary")
        let pb = pasteboard {
            let item = NSPasteboardItem()
            item.setData(Data([1, 2]), forType: binaryType)
            $0.clearContents()
            $0.writeObjects([item])
        }
        defer { pb.releaseGlobally() }

        let snapshot = await TextInserter.PasteboardSnapshot.read(
            from: pb, deadline: .now.advanced(by: .seconds(30)), helper: URL(fileURLWithPath: "/nonexistent/KeyScribe"))
        restored(snapshot, to: pb)

        #expect(snapshot?.readInChild == false)
        #expect(pb.data(forType: binaryType) == Data([1, 2]))
    }

    private func delayedHelper(delaySeconds: String, target: URL?) throws -> URL {
        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyscribe-delayed-helper-\(UUID().uuidString).sh")
        let body: String
        if let target {
            let escaped = target.path.replacingOccurrences(of: "'", with: "'\\''")
            body = "#!/bin/sh\nsleep \(delaySeconds)\nexec '\(escaped)' \"$@\"\n"
        } else {
            body = "#!/bin/sh\nexec sleep \(delaySeconds)\n"
        }
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    @Test func aSlowHelperStartStillGetsItsFullReadBudget() async throws {
        let binaryType = NSPasteboard.PasteboardType("com.keyscribe.test.binary")
        let pb = pasteboard {
            let item = NSPasteboardItem()
            item.setString("kept after slow start", forType: .string)
            item.setData(Data([0xCA, 0xFE]), forType: binaryType)
            $0.clearContents()
            $0.writeObjects([item])
        }
        defer { pb.releaseGlobally() }
        let wrapper = try delayedHelper(delaySeconds: "10", target: Self.helper)
        defer { try? FileManager.default.removeItem(at: wrapper) }

        let snapshot = await PasteboardReader.$startupBudgetSeconds.withValue(30) {
            await TextInserter.PasteboardSnapshot.read(
                from: pb, deadline: .now.advanced(by: .seconds(8)), helper: wrapper)
        }
        restored(snapshot, to: pb)

        #expect(snapshot?.readInChild == true)
        #expect(snapshot?.loss == nil)
        #expect(pb.string(forType: .string) == "kept after slow start")
        #expect(pb.data(forType: binaryType) == Data([0xCA, 0xFE]))
    }

    @Test func aSlowHelperStartAndSlowImageStillKeepsPlainText() async throws {
        let pb = pasteboard()
        defer { pb.releaseGlobally() }
        let source = try await SlowPasteboardSource(on: pb, delay: 600)
        defer { source.stop() }
        let wrapper = try delayedHelper(delaySeconds: "10", target: Self.helper)
        defer { try? FileManager.default.removeItem(at: wrapper) }

        let outcome = await finishes {
            await PasteboardReader.$startupBudgetSeconds.withValue(30) {
                await TextInserter.PasteboardSnapshot.read(
                    from: pb, deadline: .now.advanced(by: .seconds(8)), helper: wrapper)
            }
        }
        let snapshot = try #require(outcome, "Pasteboard read waited for the slow source")
        restored(snapshot, to: pb)

        #expect(snapshot?.readInChild == true)
        #expect(snapshot?.loss == .textOnly)
        #expect(pb.string(forType: .string) == "plain fallback")
        #expect(pb.data(forType: SlowPasteboardSource.slowType) == nil)
    }

    @Test func aHelperThatNeverStartsTimesOutAtTheStartupBudget() async throws {
        let pb = pasteboard {
            $0.clearContents()
            $0.setString("keepme", forType: .string)
        }
        defer { pb.releaseGlobally() }
        let stalled = try delayedHelper(delaySeconds: "600", target: nil)
        defer { try? FileManager.default.removeItem(at: stalled) }

        let outcome = await finishes {
            await PasteboardReader.$startupBudgetSeconds.withValue(0.2) {
                await TextInserter.PasteboardSnapshot.read(
                    from: pb, deadline: .now.advanced(by: .seconds(600)), helper: stalled)
            }
        }
        let snapshot = try #require(outcome, "Pasteboard read waited past the startup budget")
        #expect(snapshot == nil)
    }

    @Test func aHelperThatStartsLateAndDiesGivesNothingRatherThanOnlyTheText() async throws {
        let pb = pasteboard {
            let item = NSPasteboardItem()
            item.setString("a caption", forType: .string)
            item.setData(Data([1, 2, 3]), forType: .tiff)
            $0.clearContents()
            $0.writeObjects([item])
        }
        defer { pb.releaseGlobally() }
        let dying = try delayedHelper(delaySeconds: "2", target: nil)
        defer { try? FileManager.default.removeItem(at: dying) }

        let snapshot = await PasteboardReader.$startupBudgetSeconds.withValue(30) {
            await TextInserter.PasteboardSnapshot.read(
                from: pb, deadline: .now.advanced(by: .seconds(1)), helper: dying)
        }

        #expect(snapshot == nil)
    }

    @Test func aReadRepeatedLateStillKeepsTheWholeClipboard() async throws {
        let pb = pasteboard {
            $0.clearContents()
            $0.setString("a caption", forType: .string)
        }
        defer { pb.releaseGlobally() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keyscribe-late-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = Data([1, 2, 3])
        let packets: [(String, [String: Any])] = [
            ("stale", ["changeCount": pb.changeCount - 1, "text": "older"]),
            ("header", ["changeCount": pb.changeCount, "text": "a caption"]),
            ("items", ["items": [["public.tiff": image]]]),
        ]
        for (name, frame) in packets {
            try #require(PasteboardReader.encode(frame)).write(to: folder.appendingPathComponent(name))
        }
        let helper = folder.appendingPathComponent("helper.sh")
        try Data("""
        #!/bin/sh
        cd "$(dirname "$0")"
        if [ ! -e repeated ]; then touch repeated; sleep 12; exec cat stale; fi
        cat header; sleep 14; exec cat items
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let staged = await TextInserter.PasteboardSnapshot.$readBudgetSeconds.withValue(24) {
            await TextInserter.beginScratchPaste("dictation", on: pb, helper: helper)
        }
        let scratch = try #require(staged, "the late read was not repeated")
        scratch.snapshot.restore(to: pb)

        #expect(scratch.snapshot.loss == nil)
        #expect(pb.data(forType: .tiff) == image)
    }

    private enum FrameProgress: CaseIterable { case starting, ready, header, headerWithoutReady, items }

    @Test func framesHandleEveryStateAndEventOrdering() async throws {
        let readyPacket = try #require(PasteboardReader.encode(["ready": true]))
        let headerPacket = try #require(PasteboardReader.encode(["changeCount": 7, "text": "hello"]))
        let itemsPacket = try #require(PasteboardReader.encode(["items": [["public.utf8-plain-text": Data("hello".utf8)]]]))
        let endings: [PasteboardReader.Ending] = [.startupDeadline, .readDeadline, .endOfOutput, .cancelled]

        for progress in FrameProgress.allCases {
            for event in endings {
                let readyCount = OSAllocatedUnfairLock(initialState: 0)
                let frames = PasteboardReader.Frames { _ in
                    readyCount.withLock { $0 += 1 }
                }
                switch progress {
                case .starting:
                    break
                case .ready:
                    frames.append(readyPacket)
                case .header:
                    frames.append(readyPacket)
                    frames.append(headerPacket)
                case .headerWithoutReady:
                    frames.append(headerPacket)
                case .items:
                    frames.append(readyPacket + headerPacket + itemsPacket)
                }

                let expectedReadyCount = progress == .starting ? 0 : 1
                #expect(readyCount.withLock { $0 } == expectedReadyCount)

                frames.finish(event)
                let ignoredStartup = event == .startupDeadline && progress != .starting
                if ignoredStartup {
                    frames.finish(.endOfOutput)
                }
                let actualEnding = await frames.ended()
                #expect(actualEnding == (ignoredStartup ? .endOfOutput : event))

                frames.append(headerPacket + itemsPacket)
                let reading = frames.reading()
                switch progress {
                case .starting, .ready:
                    #expect(reading == nil)
                case .header, .headerWithoutReady:
                    #expect(reading?.changeCount == 7)
                    #expect(reading?.text == "hello")
                    #expect(reading?.items == nil)
                case .items:
                    #expect(reading?.changeCount == 7)
                    #expect(reading?.text == "hello")
                    #expect(reading?.items?.first?[.string] == Data("hello".utf8))
                }
            }
        }
    }
}
