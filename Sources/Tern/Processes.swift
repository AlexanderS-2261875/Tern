import AppKit
import CoreServices
import Observation
import Synchronization
import TernCore

nonisolated enum Shell {
    /// Runs a short command and returns its output, or nil if it could not start.
    static func capture(_ command: Command, input: String = "") async -> (status: Int32, output: Data)? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = command.executable
                process.arguments = command.arguments
                process.currentDirectoryURL = command.directory
                process.environment = Tools.childEnvironment
                let output = Pipe(), stdin = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                process.standardInput = stdin
                // Waiting with waitUntilExit would run this thread's run loop, and anything another framework left
                // on it, such as PDFKit's notice of a changed mark, would then run here instead of on the main thread.
                let finished = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in finished.signal() }
                do { try process.run() } catch { return continuation.resume(returning: nil) }
                try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try? stdin.fileHandleForWriting.close()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                finished.wait()
                continuation.resume(returning: (process.terminationStatus, data))
            }
        }
    }
}

/// Collects output between screen updates, so a program that prints in a tight loop cannot flood the main thread.
private nonisolated final class OutputBuffer: Sendable {
    private let bytes = Mutex(Data())
    private static let limit = 2_000_000

    func append(_ data: Data) {
        bytes.withLock {
            $0.append(data)
            if $0.count > Self.limit { $0 = Data($0.suffix(Self.limit / 2)) }
        }
    }

    /// Takes everything up to the last complete UTF-8 character.
    func take(final: Bool) -> String {
        bytes.withLock { data in
            var end = data.count
            if !final {
                let tail = [UInt8](data.suffix(4))
                for back in 1...4 where back <= tail.count {
                    let byte = tail[tail.count - back]
                    if byte & 0xC0 == 0x80 { continue }
                    let needed = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
                    if needed > back { end -= back }
                    break
                }
            }
            let text = String(decoding: data.prefix(end), as: UTF8.self)
            data = Data(data.suffix(data.count - end))
            return text
        }
    }
}

/// Runs programs and shows what they print.
@Observable
final class Runner {
    private(set) var isRunning = false
    private(set) var title = ""

    @ObservationIgnored let output = OutputView()
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var isCancelled = false

    /// Runs commands in order, stopping at the first failure. Returns whether all succeeded.
    func run(_ commands: [Command], title: String) async -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        isCancelled = false
        self.title = title
        output.clear()
        defer { isRunning = false }
        for command in commands {
            let status = await run(command)
            if status != 0 { return false }
        }
        return true
    }

    private func run(_ command: Command) async -> Int32 {
        output.append("› \(command.summary)\n", style: .info)
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.currentDirectoryURL = command.directory
        process.environment = Tools.childEnvironment
        let pipe = Pipe(), stdin = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = stdin

        let buffer = OutputBuffer()
        let (ended, continuation) = AsyncStream.makeStream(of: Void.self)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.yield()
            } else {
                buffer.append(data)
            }
        }
        process.terminationHandler = { _ in
            continuation.yield()
            // A background child can hold the pipe open forever; do not wait for it.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { continuation.finish() }
        }

        let start = ContinuousClock.now
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            output.append("Could not start: \(error.localizedDescription)\n", style: .failure)
            return -1
        }
        self.process = process
        input = stdin.fileHandleForWriting

        let pump = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                output.append(buffer.take(final: false))
            }
        }
        var events = 0
        for await _ in ended {
            events += 1
            if events == 2 { break }
        }
        pump.cancel()
        await pump.value
        pipe.fileHandleForReading.readabilityHandler = nil
        output.append(buffer.take(final: true))
        try? input?.close()
        input = nil
        self.process = nil

        let status = process.terminationStatus
        let duration = (ContinuousClock.now - start).formatted(.units(allowed: [.minutes, .seconds], fractionalPart: .show(length: 1)))
        if isCancelled {
            output.append("Stopped after \(duration)\n", style: .info)
            return -1
        }
        output.append(status == 0 ? "Finished in \(duration)\n" : "Exited with code \(status) after \(duration)\n",
                      style: status == 0 ? .info : .failure)
        return status
    }

    func stop() {
        guard let process, process.isRunning else { return }
        isCancelled = true
        process.terminate()
        // Some programs ignore the request, or hang while cleaning up. The program and what it started share a group.
        Task {
            try? await Task.sleep(for: .seconds(3))
            let id = process.processIdentifier
            if process.isRunning { kill(getpgid(id) == id ? -id : id, SIGKILL) }
        }
    }

    func send(_ line: String) {
        guard let input else { return }
        output.append(line + "\n", style: .info)
        try? input.write(contentsOf: Data((line + "\n").utf8))
    }
}

/// The text view behind the output panel.
final class OutputView: NSObject, NSTextViewDelegate {
    enum Style { case normal, info, failure }

    let scrollView = NSTextView.scrollableTextView()
    var openLocation: (URL, Int) -> Void = { _, _ in }
    private var textView: NSTextView { scrollView.documentView as! NSTextView }
    private static let location = try! NSRegularExpression(pattern: #"File "([^"\n]+)", line (\d+)"#)
    private static let limit = 600_000

    override init() {
        super.init()
        textView.isEditable = false
        textView.isRichText = false
        textView.usesFindBar = true
        textView.delegate = self
        textView.backgroundColor = Theme.background
        textView.textContainerInset = NSSize(width: 11, height: 4)
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        textView.setAccessibilityLabel("Output")
    }

    func clear() { textView.textStorage?.setAttributedString(NSAttributedString()) }

    func append(_ raw: String, style: Style = .normal) {
        guard !raw.isEmpty, let storage = textView.textStorage else { return }
        let text = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
        let color: NSColor = switch style {
        case .normal: Theme.text
        case .info: Theme.secondary
        case .failure: Theme.error
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(size: 12), .foregroundColor: color]
        let followsEnd = scrollView.contentView.bounds.maxY >= textView.frame.height - 40

        storage.beginEditing()
        let from = storage.mutableString.lineRange(for: NSRange(location: storage.length, length: 0)).location
        for (i, part) in text.components(separatedBy: "\r").enumerated() {
            if i > 0 {
                // A bare carriage return redraws the line, as progress bars do.
                let start = storage.mutableString.lineRange(for: NSRange(location: storage.length, length: 0)).location
                storage.deleteCharacters(in: NSRange(location: start, length: storage.length - start))
            }
            storage.append(NSAttributedString(string: part, attributes: attributes))
        }
        let scanned = NSRange(location: from, length: storage.length - from)
        let content = storage.string as NSString
        for match in Self.location.matches(in: storage.string, range: scanned) {
            let path = content.substring(with: match.range(at: 1))
            if path.hasPrefix("/"), let line = Int(content.substring(with: match.range(at: 2))),
               var link = URLComponents(url: URL(filePath: path), resolvingAgainstBaseURL: false) {
                link.fragment = "\(line)"
                if let url = link.url { storage.addAttribute(.link, value: url, range: match.range) }
            }
        }
        if storage.length > Self.limit {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - Self.limit * 3 / 4))
        }
        storage.endEditing()
        if followsEnd { textView.scrollToEndOfDocument(nil) }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, url.isFileURL else { return false }
        openLocation(URL(filePath: url.path(percentEncoded: false)), Int(url.fragment ?? "") ?? 1)
        return true
    }
}

/// Reports changes under a folder, at most a few times per second.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([String]) -> Void

    init(_ folder: URL, onChange: @escaping ([String]) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // Delivered on the main queue, as set below.
            MainActor.assumeIsolated { Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange(changed) }
        }
        stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    isolated deinit { stop() }
}
