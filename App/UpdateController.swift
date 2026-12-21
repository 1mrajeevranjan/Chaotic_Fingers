import AppKit
#if !DEBUG
import Sparkle
#endif

/// Installs new versions from mishorastudio.com without asking.
///
/// Sparkle checks the feed at launch, hourly and on wake, downloads in the
/// background, then hands over an install it would normally run at quit. That
/// install runs straight away (a quiet relaunch) unless input is locked, in
/// which case it waits for `blockingEnded()` — an update must never cut a lock
/// short. Debug builds never start the updater.
@MainActor
final class UpdateController: NSObject {
    private let isBlocking: () -> Bool

    #if !DEBUG
    private var controller: SPUStandardUpdaterController!
    private var pendingInstall: (() -> Void)?
    private var wakeObserver: NSObjectProtocol?
    /// Sparkle's minimum; also forced in code so a stored default can't stretch it.
    private static let checkInterval: TimeInterval = 60 * 60
    #endif

    init(isBlocking: @escaping () -> Bool) {
        self.isBlocking = isBlocking
        super.init()
        #if !DEBUG
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        let updater = controller.updater
        updater.automaticallyChecksForUpdates = true
        updater.automaticallyDownloadsUpdates = true
        updater.updateCheckInterval = Self.checkInterval
        // A Mac asleep through a release checks once the network is back.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                MainActor.assumeIsolated { self?.checkInBackground() }
            }
        }
        #endif
    }

    /// Runs an install that was held back while input was locked.
    func blockingEnded() {
        #if !DEBUG
        guard let install = pendingInstall else { return }
        pendingInstall = nil
        install()
        #endif
    }

    #if !DEBUG
    private func checkInBackground() {
        guard !controller.updater.sessionInProgress else { return }
        controller.updater.checkForUpdatesInBackground()
    }
    #endif
}

#if !DEBUG
extension UpdateController: @preconcurrency SPUUpdaterDelegate {
    /// The update is downloaded and ready. Taking it over (`true`) stops
    /// Sparkle waiting for the app to quit.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        if isBlocking() {
            pendingInstall = immediateInstallHandler
        } else {
            immediateInstallHandler()
        }
        return true
    }
}
#endif
