import CryptoKit
import Foundation

/// Command-line components shipped inside the app (`Contents/Resources/Helpers`), so nothing has to
/// be installed. yt-dlp can be replaced by a newer official release on request, because YouTube
/// changes often: the update lives in Application Support and the app bundle stays untouched.
enum EmbeddedHelpers {
    static var folder: URL { Bundle.main.bundleURL.appending(path: "Contents/Resources/Helpers", directoryHint: .isDirectory) }

    static func tool(_ name: String) -> URL? { executable(folder.appending(path: name)) }

    private static func executable(_ url: URL) -> URL? {
        FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    // MARK: yt-dlp

    static let updatesFolder = FileSystemPaths.inHome("Library/Application Support/ToolKit/yt-dlp")

    /// Version of the embedded copy, from the `VERSIONS` file written by Tools/build-helpers.sh.
    static var embeddedYtDlpVersion: String {
        let text = (try? String(contentsOf: folder.appending(path: "VERSIONS"), encoding: .utf8)) ?? ""
        return text.firstMatch(of: /yt-dlp ([0-9.]+)/).map { String($0.1) } ?? "0"
    }

    private static func downloadedVersions() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: updatesFolder.path(percentEncoded: false))) ?? [])
            .filter { $0.wholeMatch(of: /[0-9.]+/) != nil }
    }

    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// The newest usable yt-dlp: a downloaded update, if more recent than the embedded one.
    static var ytDlp: (url: URL, version: String)? {
        let embedded = embeddedYtDlpVersion
        if let best = downloadedVersions().max(by: { isNewer($1, than: $0) }), isNewer(best, than: embedded),
           let url = executable(updatesFolder.appending(path: "\(best)/yt-dlp_macos")) {
            return (url, best)
        }
        return executable(folder.appending(path: "yt-dlp/yt-dlp_macos")).map { ($0, embedded) }
    }

    enum UpdateResult: Sendable { case alreadyCurrent(String), updated(String) }

    /// Downloads the latest official release and installs it only if its SHA-256 matches the published list.
    static func updateYtDlp() async throws -> UpdateResult {
        struct Release: Decodable { let tag_name: String }
        let base = "https://github.com/yt-dlp/yt-dlp/releases"
        let release = try JSONDecoder().decode(Release.self, from: await fetch("https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest"))
        let version = release.tag_name
        guard version.wholeMatch(of: /[0-9.]+/) != nil else { throw VideoDownloadError.updateFailed("versione non riconosciuta") }
        let current = ytDlp?.version ?? "0"
        guard isNewer(version, than: current) else { return .alreadyCurrent(current) }

        let sums = String(decoding: try await fetch("\(base)/download/\(version)/SHA2-256SUMS"), as: UTF8.self)
        guard let expected = sums.split(separator: "\n").first(where: { $0.hasSuffix(" yt-dlp_macos.zip") })?.split(separator: " ").first else {
            throw VideoDownloadError.updateFailed("checksum non pubblicato")
        }
        let archive = try await fetch("\(base)/download/\(version)/yt-dlp_macos.zip")
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard digest == expected.lowercased() else { throw VideoDownloadError.updateFailed("il file scaricato non corrisponde al checksum ufficiale") }

        let scratch = try FileSystemPaths.makeScratchDirectory("yt-dlp-update")
        defer { FileSystemPaths.cleanupScratch(scratch) }
        let zip = scratch.appending(path: "yt-dlp.zip"), unpacked = scratch.appending(path: "unpacked")
        try archive.write(to: zip)
        try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/ditto"), arguments: ["-xk", zip.path(percentEncoded: false), unpacked.path(percentEncoded: false)])
        let check = try await ProcessRunner.runChecked(unpacked.appending(path: "yt-dlp_macos"), arguments: ["--ignore-config", "--version"])
        guard check.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == version else { throw VideoDownloadError.updateFailed("il nuovo motore non si avvia") }

        let fm = FileManager.default
        let target = updatesFolder.appending(path: version)
        try fm.createDirectory(at: updatesFolder, withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: unpacked, to: target)
        for old in downloadedVersions() where old != version { try? fm.removeItem(at: updatesFolder.appending(path: old)) }
        return .updated(version)
    }

    private static func fetch(_ address: String) async throws -> Data {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: URL(string: address)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw VideoDownloadError.updateFailed("GitHub non ha risposto") }
        return data
    }
}
