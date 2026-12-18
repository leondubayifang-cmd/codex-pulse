import Foundation
import Security

/// Launch only the signed desktop distribution at a standard installation path.
public enum DesktopIdentity {
    public static let identifier = "com.openai.codex"

    public static func installedExecutable() -> URL? {
        for root in [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")] {
            if let url = verifiedExecutable(in: root.appending(path: "ChatGPT.app")) { return url }
        }
        return nil
    }

    static func verifiedExecutable(in bundle: URL) -> URL? {
        let executable = bundle.appending(path: "Contents/MacOS/ChatGPT")
        guard executable.resolvingSymlinksInPath().path == executable.path,
              FileManager.default.isExecutableFile(atPath: executable.path),
              Bundle(url: bundle)?.executableURL?.path == executable.path else { return nil }
        let policy = """
        anchor apple generic and identifier "com.openai.codex" and
        certificate leaf[subject.OU] = "2DC432GLL2" and
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        """
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode),
                                         requirement) == errSecSuccess else { return nil }
        return executable
    }
}
