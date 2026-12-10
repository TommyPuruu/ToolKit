import Foundation

enum PrivilegedExecutorError: LocalizedError {
    case cancelledByUser
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelledByUser: return "Autorizzazione amministratore annullata."
        case .failed(let message): return "Operazione con privilegi non riuscita: \(message)"
        }
    }
}

/// One-shot administrator actions through the standard macOS authorization dialog.
/// No helper tool, daemon or `SMAppService` is installed: the elevated shell exits as soon as the
/// command finishes, so nothing keeps running after the action.
enum PrivilegedExecutor {
    /// Runs a fixed command line as root. Arguments are shell-quoted individually.
    static func run(_ executable: String, arguments: [String], prompt: String) async throws {
        let commandLine = ([executable] + arguments).map(\.shellQuoted).joined(separator: " ")
        let appleScriptLiteral = commandLine
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let promptLiteral = prompt.replacingOccurrences(of: "\"", with: "'")
        let script = "do shell script \"\(appleScriptLiteral)\" with prompt \"\(promptLiteral)\" with administrator privileges"
        let output = try await ProcessRunner.run(URL(filePath: "/usr/bin/osascript"), arguments: ["-e", script])
        guard output.succeeded else {
            if output.stderrString.contains("-128") { throw PrivilegedExecutorError.cancelledByUser }
            throw PrivilegedExecutorError.failed(output.stderrString)
        }
    }

    /// Removes root-owned junk (e.g. `/Library/Caches`, `/private/var/log`) after the guard approved each path.
    static func remove(_ urls: [URL]) async throws {
        let paths = urls.filter { FileSystemGuard.shared.check($0, for: .junkCleanup).isAllowed }
            .map { $0.path(percentEncoded: false) }
        guard !paths.isEmpty else { return }
        try await run("/bin/rm", arguments: ["-rf", "--"] + paths,
                      prompt: "ToolKit deve rimuovere \(paths.count) elementi di sistema che hai confermato.")
    }
}
