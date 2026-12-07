import AppKit
import LipSyncCore
import SwiftUI

public struct MenuBarView: View {
    @Bindable var coordinator: DictationCoordinator
    let openMainWindow: (MainWindowTab) -> Void

    public init(
        coordinator: DictationCoordinator,
        openMainWindow: @escaping (MainWindowTab) -> Void
    ) {
        self.coordinator = coordinator
        self.openMainWindow = openMainWindow
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerSection

            if !coordinator.permissions.allGranted {
                permissionsBanner
            }

            if case .loadingModel(let progress) = coordinator.state {
                loadingBanner(progress)
            }

            if let error = coordinator.lastError {
                errorBanner(error)
            }

            Divider()

            modelSection

            Divider()

            quickControlsSection

            if !coordinator.history.isEmpty {
                Divider()
                recentSection
            }

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            coordinator.permissions.refresh()
        }
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("LipSync")
                        .font(.headline)
                    statusBadge
                }
                Text(coordinator.statusSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                coordinator.toggleDictationFromUI()
            } label: {
                if case .listening = coordinator.state {
                    Label("Stop", systemImage: "stop.fill")
                } else {
                    Label("Dictate", systemImage: "mic.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(isListening ? .red : .accentColor)
            .controlSize(.small)
            .disabled(isBusy)
        }
    }

    private var isListening: Bool {
        if case .listening = coordinator.state { return true }
        return false
    }

    private var isBusy: Bool {
        switch coordinator.state {
        case .loadingModel, .transcribing: return true
        case .idle, .listening: return false
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch coordinator.state {
        case .listening:
            Text("LIVE")
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.red.opacity(0.2))
                .foregroundStyle(.red)
                .clipShape(Capsule())
        case .transcribing:
            Text("ANE")
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.blue.opacity(0.2))
                .foregroundStyle(.blue)
                .clipShape(Capsule())
        default:
            Text("⌘⇧S")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.secondary.opacity(0.15))
                .foregroundStyle(.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    private var permissionsBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Permissions Needed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)

            if coordinator.permissions.microphone != .authorized {
                HStack {
                    Image(systemName: "mic.slash.fill")
                        .foregroundStyle(.orange)
                    Text("Microphone access")
                        .font(.caption)
                    Spacer()
                    Button("Grant") {
                        Task { _ = await coordinator.permissions.requestMicrophoneAccess() }
                    }
                    .controlSize(.mini)
                }
            }

            if !coordinator.permissions.accessibilityGranted {
                HStack {
                    Image(systemName: "keyboard")
                        .foregroundStyle(.orange)
                    Text("Accessibility (to type)")
                        .font(.caption)
                    Spacer()
                    Button("Enable") {
                        coordinator.permissions.requestAccessibilityAccess()
                    }
                    .controlSize(.mini)
                    Button("Settings") {
                        coordinator.permissions.openAccessibilitySettings()
                    }
                    .controlSize(.mini)
                }
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func loadingBanner(_ progress: ModelLoadProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(progress.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.caption)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Retry") {
                coordinator.reloadCurrentModel()
            }
            .controlSize(.mini)
        }
        .padding(8)
        .background(Color.red.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Neural Engine Model")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Manage…") {
                    openMainWindow(.models)
                }
                .buttonStyle(.plain)
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
            }

            ForEach(ModelOption.allCases) { model in
                Button {
                    coordinator.selectModel(model)
                } label: {
                    HStack(spacing: 8) {
                        Image(
                            systemName: coordinator.preferences.selectedModel == model
                                ? "checkmark.circle.fill"
                                : "circle"
                        )
                        .foregroundStyle(
                            coordinator.preferences.selectedModel == model
                                ? Color.accentColor
                                : Color.secondary.opacity(0.5)
                        )
                        .font(.system(size: 13))

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(model.displayName)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                if model.isStreaming {
                                    Text("Live")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.cyan.opacity(0.18))
                                        .foregroundStyle(.cyan)
                                        .clipShape(Capsule())
                                }
                                if model.isCachedLocally {
                                    Text("Cached")
                                        .font(.system(size: 9, weight: .medium))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.green.opacity(0.15))
                                        .foregroundStyle(.green)
                                        .clipShape(Capsule())
                                }
                            }
                            Text("\(model.shortTag) · \(model.sizeEstimate)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 3.5)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(
                    coordinator.preferences.selectedModel == model
                        ? Color.accentColor.opacity(0.1)
                        : Color.clear
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .id(coordinator.cacheRefreshToken)
    }

    private var quickControlsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("⌘⇧S Mode")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $coordinator.preferences.triggerMode) {
                    ForEach(TriggerMode.allCases) { mode in
                        Text(mode.shortLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 145)
            }

            HStack {
                Text("Output")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $coordinator.preferences.outputMode) {
                    ForEach(OutputMode.allCases) { mode in
                        Text(mode.shortLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 145)
            }

            HStack(spacing: 12) {
                Toggle("Vocab boost", isOn: $coordinator.preferences.vocabularyBoostingEnabled)
                    .font(.caption)
                    .toggleStyle(.checkbox)

                Spacer()

                Button {
                    openMainWindow(.vocabulary)
                } label: {
                    Text("\(coordinator.preferences.vocabularyTerms.count) terms")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)

                Button {
                    openMainWindow(.cleanup)
                } label: {
                    Text(coordinator.preferences.cleanupMode.displayName)
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("All History (\(coordinator.history.count))…") {
                    openMainWindow(.history)
                }
                .buttonStyle(.plain)
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
            }

            ForEach(coordinator.history.prefix(3)) { entry in
                Button {
                    coordinator.copyToClipboard(entry.text)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.text)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            Text("\(entry.modelName) · \(entry.latencyLabel)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if entry.denoised {
                                Text("Denoised")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(.teal)
                            }
                            Spacer()
                            Text("Click to copy")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var footerSection: some View {
        HStack(spacing: 12) {
            Button {
                openMainWindow(.history)
            } label: {
                Label("History & Settings (⌥⌘⇧S)", systemImage: "slider.horizontal.3")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Button("Quit") {
                coordinator.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
