import AppKit
import MaclovingKit
import MaclovingOnboarding
import ReframeCore
import SwiftUI

@main
struct ReframeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var workspace = Workspace.shared
    @StateObject private var macloving = Macloving(appSlug: "reframe")

    init() {
        Preferences.register()
    }

    var body: some Scene {
        Window("Reframe", id: "main") {
            MainWindowView()
                .environment(workspace)
                // Room for every pane plus a usable canvas.
                .frame(minWidth: 1000, minHeight: 680)
                .onAppear {
                    #if DEBUG
                    if DebugSnapshots.isActive { return }
                    #endif
                    MaclovingOnboarding.showIfNeeded(pages: reframeOnboardingPages)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 880)
        .commands {
            AppCommands(workspace: workspace)
            MaclovingCommands(macloving: macloving)
            MaclovingOnboardingCommand(pages: reframeOnboardingPages)
            // The View menu has its own items for the panes.
            CommandGroup(replacing: .sidebar) {}
        }

        Settings {
            SettingsView()
                .environment(workspace)
        }
        .windowResizability(.contentSize)
    }
}

/// Handles Finder “Open With”, Dock drops, appearance, and graceful termination.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signalSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The console is dark by design, so panels, alerts and the other windows follow it.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // The install script asks a running copy to quit with SIGTERM; treat it like
        // Quit so the app shuts down cleanly (no Apple Events / Automation needed).
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in self?.quitForSignal(attempt: 0) }
        source.resume()
        signalSource = source
        // Warm capability detection off the main thread.
        Task.detached(priority: .utility) {
            _ = HardwareCapabilities.current
            ExportCoordinator.removeAbandonedFiles()
        }
        #if DEBUG
        DebugSnapshots.runIfRequested()
        #endif
    }

    /// Graceful quit requested by SIGTERM (used by the installer). Sheets must be gone
    /// before AppKit will terminate, and running exports are cancelled so partial files
    /// are removed.
    private func quitForSignal(attempt: Int) {
        let workspace = Workspace.shared
        workspace.isExportPresented = false
        workspace.isBatchExportPresented = false
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        if NSApp.windows.contains(where: { $0.attachedSheet != nil }) && attempt < 30 {
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                quitForSignal(attempt: attempt + 1)
            }
            return
        }
        NSApp.terminate(nil)
        // If AppKit declined (e.g. a system dialog is up), clean up and exit anyway.
        Task {
            try? await Task.sleep(for: .seconds(6))
            workspace.cancelAllExports()
            workspace.prepareForTermination()
            try? await Task.sleep(for: .seconds(1))
            exit(0)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Workspace.shared.importFiles(urls)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if DEBUG
        if DebugSnapshots.isActive { return false }
        #endif
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let workspace = Workspace.shared
        workspace.prepareForTermination()
        guard workspace.hasRunningExports else { return .terminateNow }
        // Cancel exports so partial files are removed, then finish quitting.
        workspace.cancelAllExports()
        Task { @MainActor in
            for _ in 0..<50 where workspace.hasRunningExports {
                try? await Task.sleep(for: .milliseconds(100))
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
