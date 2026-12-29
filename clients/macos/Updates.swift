import AppKit
import Sparkle
import SwiftUI

@MainActor
final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheck = false
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )
    private var observation: NSKeyValueObservation?
    private var installation: Task<Void, Never>?

    override init() {
        super.init()
        controller.startUpdater()
        let updater = controller.updater
        observation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let enabled = change.newValue == true
            Task { @MainActor in self?.canCheck = enabled }
        }
        if updater.automaticallyChecksForUpdates {
            updater.checkForUpdatesInBackground()
        }
    }

    func checkNow() {
        controller.checkForUpdates(nil)
    }

    // Sparkle also installs on a normal quit. Never restart during authorization,
    // an account edit, a website edit or active use of the panel.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        installation?.cancel()
        installation = Task { @MainActor in
            var idleSince: TimeInterval?
            while !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                if Self.safeToRestart {
                    if let start = idleSince, now - start >= 60 {
                        install()
                        return
                    }
                    if idleSince == nil { idleSince = now }
                } else {
                    idleSince = nil
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        return true
    }

    private static var safeToRestart: Bool {
        !NSApp.isActive && NSApp.modalWindow == nil && Monitor.activeChanges == 0 &&
            !NSApp.windows.contains { $0.attachedSheet != nil || $0.sheetParent != nil }
    }
}
