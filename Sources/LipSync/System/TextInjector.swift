import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import LipSyncCore

public enum TextInjectionError: LocalizedError {
    case accessibilityNotGranted
    case eventSourceCreationFailed

    public var errorDescription: String? {
        switch self {
        case .accessibilityNotGranted:
            return "Accessibility permission is required to type into other apps. Enable LipSync in System Settings → Privacy & Security → Accessibility."
        case .eventSourceCreationFailed:
            return "Could not create a macOS keyboard event source."
        }
    }
}

/// Injects transcribed text into whichever application currently has keyboard focus.
public enum TextInjector {
    /// Injects `text` according to the selected `OutputMode`.
    public static func inject(_ text: String, mode: OutputMode) async throws {
        guard !text.isEmpty else { return }
        guard AXIsProcessTrusted() else {
            throw TextInjectionError.accessibilityNotGranted
        }

        // Wait briefly if the user is still releasing ⌘ or ⇧ from the ⌘⇧S shortcut,
        // so held physical modifiers cannot collide with synthetic events.
        await waitForModifiersToSettle(timeout: 0.35)

        switch mode {
        case .typeKeystrokes:
            try await typeUnicodeKeystrokes(text)
        case .pastePreservingClipboard:
            try await pastePreservingClipboard(text)
        }
    }

    private static func waitForModifiersToSettle(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        let watched: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
        while Date() < deadline {
            let current = CGEventSource.flagsState(.hidSystemState)
            if current.intersection(watched).isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    /// Synthesizes individual Unicode keyboard events without modifying the clipboard.
    ///
    /// Uses `.privateState` so physical modifier keys cannot taint synthetic keystrokes,
    /// and posts real Return/Tab keycodes for control characters so editors and terminals
    /// behave identically to typing on the physical keyboard.
    private static func typeUnicodeKeystrokes(_ text: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGEventSource(stateID: .privateState) else {
                throw TextInjectionError.eventSourceCreationFailed
            }

            for scalar in text.unicodeScalars {
                switch scalar {
                case "\n", "\r":
                    postVirtualKey(CGKeyCode(kVK_Return), flags: [], source: source)
                case "\t":
                    postVirtualKey(CGKeyCode(kVK_Tab), flags: [], source: source)
                default:
                    var units = Array(String(scalar).utf16)
                    guard
                        let keyDown = CGEvent(
                            keyboardEventSource: source,
                            virtualKey: 0,
                            keyDown: true
                        ),
                        let keyUp = CGEvent(
                            keyboardEventSource: source,
                            virtualKey: 0,
                            keyDown: false
                        )
                    else {
                        continue
                    }

                    keyDown.flags = []
                    keyUp.flags = []
                    keyDown.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    keyUp.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)

                    keyDown.post(tap: .cghidEventTap)
                    keyUp.post(tap: .cghidEventTap)
                }

                // 1.5 ms pacing (~650 chars/sec): feels instantaneous while preventing
                // Electron, Chromium, and terminal apps from dropping or reordering events.
                usleep(1_500)
            }
        }.value
    }

    /// Copies text to the general pasteboard, posts `⌘V`, and restores the previous clipboard.
    @MainActor
    private static func pastePreservingClipboard(_ text: String) async throws {
        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        guard let source = CGEventSource(stateID: .privateState) else {
            throw TextInjectionError.eventSourceCreationFailed
        }

        // Small pause so pasteboard ownership settles before the target app reads it.
        try? await Task.sleep(for: .milliseconds(25))
        postVirtualKey(CGKeyCode(kVK_ANSI_V), flags: .maskCommand, source: source)

        // Restore the user's previous clipboard after the target app finishes pasting.
        try? await Task.sleep(for: .milliseconds(220))
        if pasteboard.changeCount == injectedChangeCount {
            restorePasteboard(pasteboard, from: savedItems)
        }
    }

    private static func postVirtualKey(
        _ keyCode: CGKeyCode,
        flags: CGEventFlags,
        source: CGEventSource
    ) {
        guard
            let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private struct PasteboardSnapshotItem {
        let payloads: [(NSPasteboard.PasteboardType, Data)]
    }

    @MainActor
    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [PasteboardSnapshotItem] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.compactMap { item in
            let pairs: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return pairs.isEmpty ? nil : PasteboardSnapshotItem(payloads: pairs)
        }
    }

    @MainActor
    private static func restorePasteboard(
        _ pasteboard: NSPasteboard,
        from snapshot: [PasteboardSnapshotItem]
    ) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.map { saved in
            let item = NSPasteboardItem()
            for (type, data) in saved.payloads {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}
