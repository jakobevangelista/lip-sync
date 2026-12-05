import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import Observation

public enum MicPermissionState: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
}

@MainActor
@Observable
public final class PermissionsManager {
    public private(set) var microphone: MicPermissionState = .notDetermined
    public private(set) var accessibilityGranted: Bool = false

    private var pollTask: Task<Void, Never>?

    public var allGranted: Bool {
        microphone == .authorized && accessibilityGranted
    }

    public init() {
        refresh()
    }

    public func refresh() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphone = .authorized
        case .notDetermined:
            microphone = .notDetermined
        case .denied, .restricted:
            microphone = .denied
        @unknown default:
            microphone = .denied
        }

        accessibilityGranted = AXIsProcessTrusted()
    }

    public func requestMicrophoneAccess() async -> Bool {
        refresh()
        switch microphone {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            refresh()
            return granted
        case .denied:
            openMicrophoneSettings()
            return false
        }
    }

    /// Prompts macOS to show the Accessibility authorization dialog and starts polling until granted.
    public func requestAccessibilityAccess() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
        startPollingUntilGranted()
    }

    public func openAccessibilitySettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) {
            NSWorkspace.shared.open(url)
        }
        startPollingUntilGranted()
    }

    public func openMicrophoneSettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        ) {
            NSWorkspace.shared.open(url)
        }
        startPollingUntilGranted()
    }

    public func startPollingUntilGranted() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !Task.isCancelled else { break }
                self.refresh()
                if self.allGranted {
                    break
                }
            }
            self?.pollTask = nil
        }
    }
}
