import Foundation
import Security

/// Reads code-signing state of third-party apps with the Security framework (no network:
/// notarization is checked against the stapled/cached ticket only).
enum CodeSignInspector {
    struct SignatureInfo: Sendable {
        var isSigned: Bool
        var isValid: Bool
        var isAdHoc: Bool
        var teamIdentifier: String?
        var isNotarized: Bool
        var isAppleSigned: Bool

        var summary: String {
            if !isSigned { return "Non firmata" }
            if isAppleSigned { return "Firmata da Apple" }
            if isAdHoc { return "Firma ad-hoc locale" }
            var text = "Developer ID" + (teamIdentifier.map { " (\($0))" } ?? "")
            if isNotarized { text += ", notarizzata" }
            if !isValid { text += ", firma già non valida" }
            return text
        }

        /// Changing the bundle replaces a real developer signature with an ad-hoc one.
        var modificationBreaksDeveloperSignature: Bool { isSigned && !isAdHoc && !isAppleSigned }
    }

    static func inspect(_ bundle: URL) -> SignatureInfo {
        var info = SignatureInfo(isSigned: false, isValid: false, isAdHoc: false, teamIdentifier: nil, isNotarized: false, isAppleSigned: false)
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else { return info }

        var dictionary: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        if SecCodeCopySigningInformation(code, flags, &dictionary) == errSecSuccess, let dict = dictionary as? [String: Any] {
            info.isSigned = dict[kSecCodeInfoIdentifier as String] != nil
            info.teamIdentifier = dict[kSecCodeInfoTeamIdentifier as String] as? String
            if let rawFlags = dict[kSecCodeInfoFlags as String] as? UInt32 {
                info.isAdHoc = rawFlags & 0x2 != 0 // kSecCodeSignatureAdhoc
            }
        }
        info.isValid = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        info.isAppleSigned = satisfies(code, "anchor apple")
        info.isNotarized = satisfies(code, "notarized")
        return info
    }

    private static func satisfies(_ code: SecStaticCode, _ requirementText: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// Re-seals a modified bundle with a local ad-hoc signature, keeping its entitlements.
    /// Hardened-runtime flags are dropped on purpose: library validation would reject the
    /// re-signed frameworks, which no longer carry the original Team ID.
    static func adHocResign(_ bundle: URL) async throws {
        guard FileSystemGuard.shared.check(bundle.appending(path: "Contents/Info.plist"), for: .bundleMaintenance).isAllowed else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/codesign"),
                                           arguments: ["--force", "--deep", "--sign", "-",
                                                       "--preserve-metadata=entitlements,identifier",
                                                       bundle.path(percentEncoded: false)])
        try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/codesign"),
                                           arguments: ["--verify", "--deep", bundle.path(percentEncoded: false)])
    }
}
