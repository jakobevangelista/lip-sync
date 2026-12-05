import AppKit
import FluidAudio
import Foundation
import LipSyncCore
import os
import SwiftUI

private let openMainWindowNotification = Notification.Name("com.jakobevangelista.lipsync.openMainWindow")

@main
enum LipSyncLauncher {
    static func main() {
        let args = CommandLine.arguments
        if let testIndex = args.firstIndex(of: "--self-test") {
            let wavPath = args.indices.contains(testIndex + 1) ? args[testIndex + 1] : nil
            let modelArg: ModelOption
            if let modelIndex = args.firstIndex(of: "--model"),
               args.indices.contains(modelIndex + 1),
               let parsed = ModelOption(rawValue: args[modelIndex + 1])
            {
                modelArg = parsed
            } else {
                modelArg = .defaultModel
            }
            let denoise = args.contains("--denoise")

            runSelfTest(wavPath: wavPath, model: modelArg, denoise: denoise)
            return
        }

        LipSyncApp.main()
    }

    private static func runSelfTest(wavPath: String?, model: ModelOption, denoise: Bool) {
        guard let wavPath else {
            fputs("usage: LipSync --self-test <audio-file> [--model parakeet-ultra|bark3-clean|phonon-2.5|parakeet-v3] [--denoise]\n", stderr)
            exit(2)
        }

        let semaphore = DispatchSemaphore(value: 0)
        let exitCode = OSAllocatedUnfairLock<Int32>(initialState: 0)

        Task.detached {
            do {
                let engine = TranscriptionEngine()
                print("Loading \(model.displayName) onto Apple Neural Engine...")
                fflush(stdout)

                try await engine.load(model: model) { progress in
                    let pct = Int((progress.fraction * 100).rounded())
                    print("[\(pct)%] \(progress.statusText)")
                    fflush(stdout)
                }

                let fileURL = URL(fileURLWithPath: wavPath)
                let result: TranscriptionOutput
                if denoise {
                    print("Running LocalVQE neural denoiser...")
                    fflush(stdout)
                    let enhancer = AudioEnhancer()
                    try await enhancer.prepare()
                    let converter = AudioConverter()
                    let samples = try converter.resampleAudioFile(fileURL)
                    let denoised = try await enhancer.enhance(samples)
                    result = try await engine.transcribe(samples16k: denoised)
                } else {
                    result = try await engine.transcribeFile(at: fileURL)
                }

                let ms = Int((result.processingTime * 1000).rounded())
                let rtf = String(format: "%.1f", result.realTimeFactor)

                print("TRANSCRIPT: \(result.text)")
                print(
                    String(
                        format: "AUDIO: %.2fs | INFERENCE: %dms | SPEED: %@x realtime | CONFIDENCE: %.3f",
                        result.audioDuration,
                        ms,
                        rtf,
                        result.confidence
                    )
                )
                fflush(stdout)
            } catch {
                fputs("SELF-TEST ERROR: \(error.localizedDescription)\n", stderr)
                exitCode.withLock { $0 = 1 }
            }
            semaphore.signal()
        }

        semaphore.wait()
        exit(exitCode.withLock { $0 })
    }
}

struct LipSyncApp: App {
    @NSApplicationDelegateAdaptor(LipSyncAppDelegate.self) private var appDelegate
    @State private var coordinator: DictationCoordinator

    init() {
        let coordinator = DictationCoordinator()
        _coordinator = State(initialValue: coordinator)
        LipSyncAppDelegate.sharedCoordinator = coordinator
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(coordinator: coordinator) { tab in
                coordinator.openMainWindow(tab: tab)
            }
        } label: {
            Image(systemName: coordinator.menuBarSymbolName)
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class LipSyncAppDelegate: NSObject, NSApplicationDelegate {
    static var sharedCoordinator: DictationCoordinator?
    private var openObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // If another LipSync instance is already running, tell it to open the History & Settings
        // window and exit cleanly rather than spawning a duplicate menu bar icon.
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0 != NSRunningApplication.current }
            if !others.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(
                    openMainWindowNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                NSApp.terminate(nil)
                return
            }
        }

        openObserver = DistributedNotificationCenter.default().addObserver(
            forName: openMainWindowNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                Self.sharedCoordinator?.openMainWindow()
            }
        }

        Self.sharedCoordinator?.start()

        if CommandLine.arguments.contains("--open") {
            Self.sharedCoordinator?.openMainWindow(tab: .history)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.sharedCoordinator?.openMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let openObserver {
            DistributedNotificationCenter.default().removeObserver(openObserver)
        }
        Self.sharedCoordinator?.shutdown()
    }
}
