import Darwin
import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: Data
    public let truncated: Bool
    public let stopped: Bool
    public var text: String { String(decoding: output, as: UTF8.self) }
}

/// One instance owns one process. Stop requests are synchronized with launch,
/// including a click that lands before the worker starts. The output pipe is
/// drained continuously and bounded even when a command never exits.
public final class LocalCommand: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopRequested = false
    private var signalled = false
    private var ownsGroup = false
    private var started = false

    public init() {}

    public var pid: pid_t? {
        lock.lock()
        defer { lock.unlock() }
        guard let process, process.isRunning else { return nil }
        return process.processIdentifier
    }

    public func owns(_ pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let process, process.isRunning, pid > 1 else { return false }
        let leader = process.processIdentifier
        return pid == leader || (ownsGroup && getpgid(pid) == leader)
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopRequested = true
        send(SIGTERM)
    }

    private func send(_ signal: Int32) {
        guard let process, process.isRunning, process.processIdentifier > 1,
              !signalled || signal == SIGKILL else { return }
        let pid = process.processIdentifier
        if ownsGroup, getpgid(pid) == pid { Darwin.kill(-pid, signal) }
        else { Darwin.kill(pid, signal) }
        signalled = true
    }

    /// Synchronous by design for CLI use. Call on a worker from the app.
    public func run(_ words: [String], in directory: String, timeout: TimeInterval? = nil,
                    limit: Int = 64 * 1024, keepTail: Bool = true, stderr: Bool = true,
                    tee: Bool = false, environment: [String: String]? = nil,
                    onStart: (@Sendable (pid_t) -> Void)? = nil) throws -> CommandResult {
        let p = Process()
        let pipe = Pipe()
        let errorPipe = tee && stderr ? Pipe() : nil
        p.executableURL = try DeveloperCommand.resolve(words)
        p.arguments = Array(words.dropFirst())
        p.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        var env = environment ?? ProcessInfo.processInfo.environment
        if environment == nil { env["PATH"] = DeveloperCommand.path }
        env["PWD"] = directory
        p.environment = env
        p.standardInput = tee ? FileHandle.standardInput : FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = stderr ? (errorPipe ?? pipe) : FileHandle.nullDevice
        let readers = [pipe.fileHandleForReading, errorPipe?.fileHandleForReading].compactMap { $0 }
        defer { for reader in readers { try? reader.close() } }
        lock.lock()
        guard !started, !stopRequested else { lock.unlock(); throw CancellationError() }
        started = true
        lock.unlock()
        try p.run()
        lock.lock()
        process = p
        ownsGroup = getpgid(p.processIdentifier) == p.processIdentifier
        if stopRequested { send(SIGTERM) }
        lock.unlock()
        onStart?(p.processIdentifier)
        defer { lock.lock(); process = nil; lock.unlock() }
        var items = readers.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0) }
        let descriptorCount = nfds_t(items.count)
        var bytes = [UInt8](repeating: 0, count: 32_768)
        var output = Data()
        var truncated = false
        let cap = max(0, limit)
        var timeoutHit = false
        var shutdown: TimeInterval?
        var ended: TimeInterval?
        let start = ProcessInfo.processInfo.systemUptime
        while true {
            let time = ProcessInfo.processInfo.systemUptime
            timeoutHit = timeoutHit || timeout.map { time - start >= $0 } == true
            lock.lock()
            if stopRequested || timeoutHit || Task.isCancelled {
                if shutdown == nil { shutdown = time; send(SIGTERM) }
                if let shutdown, time - shutdown > 2.5 { send(SIGKILL) }
            }
            lock.unlock()
            let running = p.isRunning
            let eof = items.allSatisfy { $0.fd < 0 }
            if !running {
                if ended == nil { ended = time }
                // A background descendant may keep a pipe open after exit.
                if eof || time - (ended ?? time) > 0.3 { break }
            }
            if eof { usleep(time - start > 1 ? 100_000 : 10_000); continue }
            let ready = Darwin.poll(&items, descriptorCount, running ? 200 : 10)
            guard ready >= 0 else {
                if errno == EINTR { continue }
                stop()
                break
            }
            if ready == 0 {
                if !running { break }
                continue
            }
            for index in items.indices where items[index].fd >= 0 && items[index].revents != 0 {
                let count = Darwin.read(items[index].fd, &bytes, bytes.count)
                if count <= 0 {
                    if count < 0 && errno == EINTR { continue }
                    items[index].fd = -1
                    continue
                }
                let slice = Data(bytes.prefix(count))
                if tee {
                    let stream = index == 0 ? FileHandle.standardOutput : FileHandle.standardError
                    do { try stream.write(contentsOf: slice) }
                    catch { stop() }
                }
                if keepTail || output.count < cap { output.append(slice) }
                else { truncated = true }
                if output.count > cap {
                    truncated = true
                    output = keepTail ? Data(output.suffix(cap)) : Data(output.prefix(cap))
                }
            }
        }
        p.waitUntilExit()
        if timeoutHit { throw DeveloperError.timeout }
        if Task.isCancelled { throw CancellationError() }
        lock.lock()
        let stopped = stopRequested
        lock.unlock()
        let status = p.terminationReason == .uncaughtSignal ? 128 + p.terminationStatus : p.terminationStatus
        return CommandResult(status: status, output: output, truncated: truncated, stopped: stopped)
    }
}
