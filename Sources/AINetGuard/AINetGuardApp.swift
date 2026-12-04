import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: MonitorEngine?
    private var statusController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let engine = MonitorEngine(startLoops: true)
        self.engine = engine
        self.statusController = StatusItemController(engine: engine)
        UpdateManager.shared.startBackgroundChecks(engine: engine)
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.shutdownGuardProxy()
        engine?.resumeAllFrozenApps()
        engine?.flushStats()
    }
}

@main
enum AINetGuardEntryPoint {
    private static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        let args = CommandLine.arguments
        if CLIRunner.shouldHandle(arguments: args) {
            let code = CLIRunner.run(arguments: args)
            exit(code)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.run()
    }
}
