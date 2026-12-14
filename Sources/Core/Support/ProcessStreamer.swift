import Darwin
import Foundation

/// Runs a long child process and delivers its output line by line. Cancelling the task, or quitting
/// the app, also stops the processes the child started (yt-dlp launches FFmpeg and QuickJS).
enum ProcessStreamer {
    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var pids = Set<pid_t>()
        func insert(_ pid: pid_t) { lock.lock(); pids.insert(pid); lock.unlock() }
        func remove(_ pid: pid_t) { lock.lock(); pids.remove(pid); lock.unlock() }
        var all: Set<pid_t> { lock.lock(); defer { lock.unlock() }; return pids }
    }

    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data(), pending = Data()
        private let onLine: (@Sendable (String) -> Void)?
        init(_ onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            var lines: [String] = []
            if onLine != nil {
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                    pending = Data(pending[pending.index(after: newline)...])
                }
            }
            lock.unlock()
            lines.forEach { onLine?($0) }
        }
        var contents: Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    private static let registry = Registry()

    static func run(_ executable: URL, arguments: [String], onLine: (@Sendable (String) -> Void)? = nil) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8", "PYTHONUNBUFFERED": "1"]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let outSink = Sink(onLine), errSink = Sink(nil)

        // Each pipe has one reader, so chunks stay in order; the result waits for both and for the exit.
        let group = DispatchGroup()
        group.enter()
        process.terminationHandler = { _ in group.leave() }
        try Task.checkCancellation()
        do { try process.run() } catch { throw ProcessRunnerError.launchFailed(error.localizedDescription) }
        let pid = process.processIdentifier
        registry.insert(pid)
        for (pipe, sink) in [(out, outSink), (err, errSink)] {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty { sink.append(chunk) }
            }
        }
        return try await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                group.notify(queue: .global()) { continuation.resume() }
            }
            registry.remove(pid)
            try Task.checkCancellation()
            return ProcessOutput(status: process.terminationStatus, stdout: outSink.contents, stderr: errSink.contents)
        } onCancel: {
            terminateTree(pid)
        }
    }

    static func terminateAll() { registry.all.forEach(terminateTree) }

    private static func terminateTree(_ pid: pid_t) {
        for child in children(of: pid) { terminateTree(child) }
        kill(pid, SIGTERM)
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        return count > 0 ? Array(buffer.prefix(Int(count))) : []
    }
}
