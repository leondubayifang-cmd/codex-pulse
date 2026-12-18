import AppKit
import PulseCore
import ServiceManagement

@main
enum PulseApplication {
    @MainActor
    static func main() {
        if CommandLine.arguments.count == 2, let command = LoginItemCommand(rawValue: CommandLine.arguments[1]) {
            guard Bundle.main.bundleIdentifier == "local.codexpulse.monitor",
                  Bundle.main.bundleURL.pathExtension == "app" else { exit(2) }
            let service = SMAppService.mainApp
            do {
                let result = try command.run(status: { service.status }, register: { try service.register() })
                print("login=\(result)")
            } catch {
                print("login=\(LoginItemCommand.label(service.status)) error=\((error as NSError).code)")
                exit(1)
            }
            return
        }
        if CommandLine.arguments.dropFirst().first == "--pulse-session" {
            guard CommandLine.arguments.count == 3, let pid = pid_t(CommandLine.arguments[2]) else { return }
            Task.detached {
                await SessionWorker.serve(pid: pid)
                exit(0)
            }
            dispatchMain()
        }
        let app = NSApplication.shared
        let delegate = AppController()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
