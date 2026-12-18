import Foundation
import Security

/// Only the reviewed Dream Skin 1.5.26 distribution has a known interactive
/// apply flow. Other builds can still reconnect through their own menu bar.
public enum SkinRecovery {
    public static func installedEntry() -> URL? {
        verifiedEntry(in: URL(fileURLWithPath: "/Applications/Codex Dream Skin.app"))
    }

    static func verifiedEntry(in bundle: URL) -> URL? {
        // The bundle is ad hoc signed. Check both architecture-specific code
        // hashes and the sealed resources, not just a self-declared bundle ID.
        let policy = """
        identifier "cc.dreamskin.menubar" and
        (cdhash H"a71d84a7f492f99c32d4a17a656edbebf8f1b4e5" or cdhash H"adc13a5cfd73691f8a0c185156a812035b31491e")
        """
        let script = bundle.appending(path: "Contents/Resources/engine/scripts/apply-from-menubar-macos.sh")
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard script.resolvingSymlinksInPath().path == script.path,
              FileManager.default.isExecutableFile(atPath: script.path),
              SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures),
                                         requirement) == errSecSuccess else { return nil }
        return script
    }
}
