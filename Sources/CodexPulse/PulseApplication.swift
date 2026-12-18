import AppKit

@main
enum PulseApplication {
    @MainActor
    static func main() {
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
