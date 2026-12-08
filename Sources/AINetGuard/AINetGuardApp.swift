import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let showPanelNotification = Notification.Name("com.denszh.ainetguard.showPanel")

    private var engine: MonitorEngine?
    private var statusController: StatusItemController?
    private var reopenObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.denszh.ainetguard"
        let myPID = getpid()
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPID }
        if let existing = others.first {
            DistributedNotificationCenter.default().postNotificationName(
                Self.showPanelNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            existing.activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        let engine = MonitorEngine(startLoops: true)
        self.engine = engine
        self.statusController = StatusItemController(engine: engine)
        StarPromptStore.shared.recordLaunchIfNeeded()
        UpdateManager.shared.cleanupObsoleteStagedUpdates()
        UpdateManager.shared.startBackgroundChecks(engine: engine)

        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.showPanelNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                StatusItemController.shared?.showPanel()
            }
        }

        let args = CommandLine.arguments
        let launchHidden = args.contains("--minimized") || args.contains("--background")
        if !launchHidden {
            let needsOnboarding = !engine.settings.isExistingConfiguredUser
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                if needsOnboarding {
                    OnboardingWindowController.shared.show(engine: engine, initialStep: .scan)
                } else {
                    self?.statusController?.showPanel()
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusController?.showPanel()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let reopenObserver {
            DistributedNotificationCenter.default().removeObserver(reopenObserver)
        }
        engine?.shutdownGuardProxy()
        engine?.resumeAllFrozenApps()
        engine?.flushStats()
        UpdateManager.shared.applyStagedUpdateOnQuitIfNeeded()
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
