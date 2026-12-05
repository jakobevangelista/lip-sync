import AppKit
import SwiftUI

/// Owns the native macOS History & Settings `NSWindow`, ensuring reliable presentation
/// from the menu bar, global `⌥⌘⇧S` shortcut, floating HUD, or Spotlight/re-launch
/// even when LipSync runs as a menu-bar-only `.accessory` app.
@MainActor
public final class MainWindowController: NSObject, NSWindowDelegate {
    private let coordinator: DictationCoordinator
    private let tabState = MainWindowTabState()
    private var window: NSWindow?

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    public func show(tab: MainWindowTab? = nil) {
        if let tab {
            tabState.selectedTab = tab
        }

        let window = ensureWindow()
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    public func toggle(tab: MainWindowTab? = nil) {
        if let window, window.isVisible, window.isKeyWindow {
            window.close()
        } else {
            show(tab: tab)
        }
    }

    public func close() {
        window?.close()
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }

        let rootView = MainWindowRootView(coordinator: coordinator, tabState: tabState)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "LipSync"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 780, height: 520))
        window.minSize = NSSize(width: 680, height: 460)
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self

        self.window = window
        return window
    }

    public func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            if self.window?.isVisible != true {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

@MainActor
@Observable
private final class MainWindowTabState {
    var selectedTab: MainWindowTab = .history
}

private struct MainWindowRootView: View {
    let coordinator: DictationCoordinator
    @Bindable var tabState: MainWindowTabState

    var body: some View {
        HistoryAndSettingsView(
            coordinator: coordinator,
            selectedTab: $tabState.selectedTab
        )
    }
}
