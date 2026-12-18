import AppKit
import Darwin
import PulseCore
import PulseLaunch
import Security

struct DesktopLaunch: Sendable {
    let pid: pid_t
    let output: Int32
    let input: Int32

    @MainActor static var alreadyRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: DesktopIdentity.identifier).isEmpty
    }

    @MainActor static var existingPID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: DesktopIdentity.identifier)
            .first(where: { !$0.isTerminated && $0.processIdentifier > 1 })?.processIdentifier
    }

    /// The auxiliary executable and composer script must still be part of
    /// the signed build. No user-provided helper or desktop path is accepted.
    private static func bundledGuard() -> URL? {
        let bundle = Bundle.main.bundleURL
        let helper = bundle.appending(path: "Contents/Helpers/PulseGuard")
        var code: SecStaticCode?
        guard helper.resolvingSymlinksInPath().path == helper.path,
              FileManager.default.isExecutableFile(atPath: helper.path),
              SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode),
                                         nil) == errSecSuccess else { return nil }
        return helper
    }

    static func start() async throws -> DesktopLaunch {
        guard let executable = DesktopIdentity.installedExecutable() else { throw ComposerIssue.invalid }
        guard let helper = bundledGuard() else { throw ComposerIssue.missingScript }
        guard await !alreadyRunning, !Task.isCancelled else { throw ComposerIssue.closed }
        var pid: pid_t = -1
        var output: Int32 = -1, input: Int32 = -1
        let status = pulse_spawn(executable.path, helper.path, &pid, &output, &input)
        guard status == 0 else { throw ComposerIssue.launchFailed }
        return DesktopLaunch(pid: pid, output: output, input: input)
    }

    func onExit(_ callback: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.global(qos: .utility).async {
            var result: Int32 = 0
            while waitpid(pid, &result, 0) < 0 && errno == EINTR {}
            DispatchQueue.main.async { callback() }
        }
    }
}
