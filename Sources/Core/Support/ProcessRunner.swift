import Foundation

/// Result of a finished child process.
struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data

    var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    var stderrString: String { String(decoding: stderr, as: UTF8.self) }
    var succeeded: Bool { status == 0 }
}

enum ProcessRunnerError: LocalizedError {
    case launchFailed(String)
    case failed(tool: String, status: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let message):
            return "Impossibile avviare il processo: \(message)"
        case let .failed(tool, status, message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(tool) è terminato con codice \(status)\(trimmed.isEmpty ? "" : ": \(trimmed.suffix(400))")"
        }
    }
}

/// Thread-safe byte accumulator used by pipe readability handlers.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ data: Data) {
        lock.lock(); storage.append(data); lock.unlock()
    }

    var data: Data {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

/// Runs short-lived local executables. Every process is a child of the app and dies with it:
/// nothing is left running in the background once a job completes or the app quits.
enum ProcessRunner {
    /// Runs `executable` and waits for it. Cancelling the calling task terminates the child.
    static func run(_ executable: URL,
                    arguments: [String],
                    currentDirectory: URL? = nil,
                    environment: [String: String]? = nil) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        if let environment {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        process.qualityOfService = .utility

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        let outBox = DataBox(), errBox = DataBox()
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { outBox.append(chunk) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { errBox.append(chunk) }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessOutput, Error>) in
                process.terminationHandler = { finished in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    let restOut = (try? outPipe.fileHandleForReading.readToEnd()) ?? nil
                    let restErr = (try? errPipe.fileHandleForReading.readToEnd()) ?? nil
                    if let restOut { outBox.append(restOut) }
                    if let restErr { errBox.append(restErr) }
                    continuation.resume(returning: ProcessOutput(status: finished.terminationStatus,
                                                                 stdout: outBox.data,
                                                                 stderr: errBox.data))
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: ProcessRunnerError.launchFailed(error.localizedDescription))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// Like `run`, but throws when the exit status is not zero.
    @discardableResult
    static func runChecked(_ executable: URL,
                           arguments: [String],
                           currentDirectory: URL? = nil,
                           environment: [String: String]? = nil) async throws -> ProcessOutput {
        let output = try await run(executable, arguments: arguments,
                                   currentDirectory: currentDirectory, environment: environment)
        guard output.succeeded else {
            let message = output.stderrString.isEmpty ? output.stdoutString : output.stderrString
            throw ProcessRunnerError.failed(tool: executable.lastPathComponent, status: output.status, message: message)
        }
        return output
    }
}
