import AppKit
import LipSyncCore
import SwiftUI

public enum MainWindowTab: String, CaseIterable, Identifiable {
    case history = "History"
    case vocabulary = "Vocabulary"
    case cleanup = "Cleanup"
    case models = "Models"
    case general = "General"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .vocabulary: return "text.book.closed"
        case .cleanup: return "sparkles"
        case .models: return "cpu"
        case .general: return "gearshape"
        }
    }
}

public struct HistoryAndSettingsView: View {
    @Bindable var coordinator: DictationCoordinator
    @Binding var selectedTab: MainWindowTab

    public init(coordinator: DictationCoordinator, selectedTab: Binding<MainWindowTab>) {
        self.coordinator = coordinator
        self._selectedTab = selectedTab
    }

    public var body: some View {
        NavigationSplitView {
            List(MainWindowTab.allCases, selection: $selectedTab) { tab in
                Label {
                    HStack {
                        Text(tab.rawValue)
                        Spacer()
                        if tab == .history && !coordinator.history.isEmpty {
                            sidebarCount(coordinator.history.count)
                        } else if tab == .vocabulary && !coordinator.preferences.vocabularyTerms.isEmpty {
                            sidebarCount(coordinator.preferences.vocabularyTerms.count)
                        }
                    }
                } icon: {
                    Image(systemName: tab.iconName)
                }
                .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 215)
        } detail: {
            Group {
                switch selectedTab {
                case .history:
                    HistoryTabView(coordinator: coordinator)
                case .vocabulary:
                    VocabularyTabView(coordinator: coordinator)
                case .cleanup:
                    CleanupTabView(coordinator: coordinator)
                case .models:
                    ModelsTabView(coordinator: coordinator)
                case .general:
                    GeneralTabView(coordinator: coordinator)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 700, minHeight: 470)
        .onAppear {
            coordinator.permissions.refresh()
            coordinator.refreshInputDevices()
        }
    }

    private func sidebarCount(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption2.monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.secondary.opacity(0.16))
            .clipShape(Capsule())
    }
}

// MARK: - History Tab

private struct HistoryTabView: View {
    let coordinator: DictationCoordinator
    @State private var searchQuery = ""
    @State private var expandedRawIDs: Set<UUID> = []
    @State private var copiedID: UUID?
    @State private var showClearConfirmation = false

    private var filteredRecords: [TranscriptRecord] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return coordinator.history }
        return coordinator.history.filter { record in
            record.text.localizedCaseInsensitiveContains(q)
                || record.rawText.localizedCaseInsensitiveContains(q)
                || record.modelName.localizedCaseInsensitiveContains(q)
                || record.boostedTerms.contains(where: { $0.localizedCaseInsensitiveContains(q) })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search transcriptions…", text: $searchQuery)
                        .textFieldStyle(.plain)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                if !coordinator.history.isEmpty {
                    Button("Clear All", role: .destructive) {
                        showClearConfirmation = true
                    }
                    .controlSize(.small)
                }
            }
            .padding(14)

            Divider()

            if filteredRecords.isEmpty {
                ContentUnavailableView(
                    coordinator.history.isEmpty ? "No Transcriptions Yet" : "No Matches",
                    systemImage: coordinator.history.isEmpty ? "waveform" : "magnifyingglass",
                    description: Text(
                        coordinator.history.isEmpty
                            ? "Press ⌘⇧S anywhere on your Mac to dictate. Past transcriptions will appear here."
                            : "Try a different search query."
                    )
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredRecords) { record in
                            historyRow(record)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .confirmationDialog(
            "Clear all transcription history?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive) {
                coordinator.clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func historyRow(_ record: TranscriptRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(record.text)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if record.wasModifiedByCleanup && expandedRawIDs.contains(record.id) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("RAW ASR OUTPUT")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(record.rawText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            HStack(spacing: 8) {
                Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                chip(record.modelName)
                if record.streamed {
                    chip("Live", tint: .cyan)
                }
                chip(String(format: "%.1fs → %@", record.audioDuration, record.latencyLabel))

                if record.denoised {
                    chip("Denoised", tint: .teal)
                }
                if !record.boostedTerms.isEmpty {
                    chip("Boosted: \(record.boostedTerms.joined(separator: ", "))", tint: .indigo)
                }
                if record.wasModifiedByCleanup {
                    Button {
                        if expandedRawIDs.contains(record.id) {
                            expandedRawIDs.remove(record.id)
                        } else {
                            expandedRawIDs.insert(record.id)
                        }
                    } label: {
                        chip(
                            expandedRawIDs.contains(record.id) ? "Hide raw" : "Cleaned · Show raw",
                            tint: .purple
                        )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button {
                    coordinator.copyToClipboard(record.text)
                    copiedID = record.id
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        if copiedID == record.id {
                            copiedID = nil
                        }
                    }
                } label: {
                    Label(
                        copiedID == record.id ? "Copied" : "Copy",
                        systemImage: copiedID == record.id ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    coordinator.deleteHistoryRecord(id: record.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Delete transcription")
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func chip(_ label: String, tint: Color = .secondary) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12))
            .foregroundStyle(tint)
            .clipShape(Capsule())
    }
}

// MARK: - Vocabulary Tab (Decoder-Level CTC Boosting)

private struct VocabularyTabView: View {
    @Bindable var coordinator: DictationCoordinator
    @State private var newTerm = ""
    @State private var newAliases = ""

    var body: some View {
        Form {
            Section("Decoder-Level Acoustic Boosting (CTC 110M)") {
                Toggle(isOn: $coordinator.preferences.vocabularyBoostingEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Enable CTC acoustic vocabulary boosting")
                            if coordinator.isPreparingVocabulary {
                                ProgressView()
                                    .controlSize(.mini)
                            } else if coordinator.isVocabularyReady {
                                Text("Active")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.15))
                                    .foregroundStyle(.green)
                                    .clipShape(Capsule())
                            } else if CtcVocabularyCache.isCached {
                                Text("Cached")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.15))
                                    .foregroundStyle(.secondary)
                                    .clipShape(Capsule())
                            }
                        }
                        Text("Scores your custom names, projects, and jargon against audio log-probabilities using NVIDIA's 110M CTC word spotter (~130 MB). Works with both live Parakeet Unified and batch models.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let status = coordinator.vocabularyStatusText {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let error = coordinator.vocabularyError {
                    Text("Vocabulary booster error: \(error)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Boosted Terms") {
                if coordinator.preferences.vocabularyTerms.isEmpty {
                    Text("Add project names, libraries, or proper nouns (e.g. Inngest, T3 Code, futsal, Ball Knowledge) so LipSync recognizes them from your voice.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(coordinator.preferences.vocabularyTerms) { entry in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.term)
                                    .font(.body.weight(.medium))
                                if !entry.aliases.isEmpty {
                                    Text("Sounds like: \(entry.aliases.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button(role: .destructive) {
                                coordinator.removeVocabularyTerm(id: entry.id)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Term (e.g. Inngest)", text: $newTerm)
                            .textFieldStyle(.roundedBorder)
                        TextField("Optional sounds-like aliases (e.g. in gist, ingest)", text: $newAliases)
                            .textFieldStyle(.roundedBorder)
                        Button("Add") {
                            coordinator.addVocabularyTerm(term: newTerm, aliasesRaw: newAliases)
                            newTerm = ""
                            newAliases = ""
                        }
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    Text("Terms shorter than 3 characters are skipped by CTC to avoid false positives. For exact casing tweaks on short words, use Custom Word Replacements in Cleanup.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
        }
        .formStyle(.grouped)
        .id(coordinator.cacheRefreshToken)
    }
}

// MARK: - Cleanup Tab

private struct CleanupTabView: View {
    @Bindable var coordinator: DictationCoordinator
    @State private var newFrom = ""
    @State private var newTo = ""
    @State private var sampleInput = "Um, this is a a test of lip sync in, uh, t3 code."

    var body: some View {
        Form {
            Section("Audio Preprocessing (Batch Models)") {
                if coordinator.preferences.selectedModel.isStreaming {
                    Text("Note: Parakeet Unified streams live directly from your mic; silence trimming and LocalVQE apply when using batch models (Parakeet Ultra, Bark 3.0 Clean, Phonon-2.5, TDT v3).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle(isOn: $coordinator.preferences.trimSilenceEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trim leading & trailing silence")
                        Text("Removes quiet dead air before you speak and after you press stop, keeping 250 ms safety padding.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $coordinator.preferences.normalizeAudioEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Boost quiet microphone input")
                        Text("Gently normalizes quiet speech toward an optimal level without amplifying silent rooms.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $coordinator.preferences.neuralDenoiseEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Neural noise suppression & dereverb (LocalVQE)")
                            if coordinator.isPreparingDenoiser {
                                ProgressView()
                                    .controlSize(.mini)
                            } else if coordinator.isDenoiserReady && coordinator.preferences.neuralDenoiseEnabled {
                                Text("Ready")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.15))
                                    .foregroundStyle(.green)
                                    .clipShape(Capsule())
                            }
                        }
                        Text("Runs a 4.8M-parameter local denoiser (~19 MB download) to strip fan noise, keyboard clatter, and room echo before transcription.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let denoiserError = coordinator.denoiserError {
                    Text("LocalVQE error: \(denoiserError)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack {
                    Picker("Microphone", selection: Binding<String>(
                        get: { coordinator.preferences.preferredInputDeviceUID ?? "" },
                        set: { coordinator.preferences.preferredInputDeviceUID = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("System Default").tag("")
                        ForEach(coordinator.availableInputDevices) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }

                    Button {
                        coordinator.refreshInputDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh microphone list")
                }
            }

            Section("Transcript Cleanup (After Speech Model)") {
                Picker("Cleanup Mode", selection: $coordinator.preferences.cleanupMode) {
                    ForEach(TranscriptCleanupMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(coordinator.preferences.cleanupMode.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if coordinator.preferences.cleanupMode == .appleIntelligence {
                    let status = coordinator.appleIntelligenceStatus
                    HStack(spacing: 6) {
                        Image(systemName: status.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(status.isAvailable ? .green : .orange)
                        Text(status.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    TextField(
                        "Optional extra style guidance (e.g. \"Keep casual, use concise sentences\")",
                        text: $coordinator.preferences.customCleanupInstructions
                    )
                    .textFieldStyle(.roundedBorder)
                }

                Text("Tip: Switching your ASR model to **Bark 3.0 Clean** in the Models tab also drops fillers (\"um\", \"uh\"), false starts, and repeats directly inside the Neural Engine speech model.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Custom Word Replacements (Post-ASR Find & Replace)") {
                ForEach(coordinator.preferences.replacements) { rule in
                    HStack(spacing: 8) {
                        Text(rule.from)
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(rule.to)
                            .font(.body.monospaced())
                        Spacer()
                        Button(role: .destructive) {
                            coordinator.removeReplacement(id: rule.id)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }

                HStack(spacing: 8) {
                    TextField("Spoken phrase (e.g. t3 code)", text: $newFrom)
                        .textFieldStyle(.roundedBorder)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    TextField("Replace with (e.g. T3 Code)", text: $newTo)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        coordinator.addReplacement(from: newFrom, to: newTo)
                        newFrom = ""
                        newTo = ""
                    }
                    .disabled(newFrom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Live preview (Light + Replacements):")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("Try sample text", text: $sampleInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Text(
                        TextCleanup.clean(
                            sampleInput,
                            mode: coordinator.preferences.cleanupMode == .off ? .off : .light,
                            replacements: coordinator.preferences.replacements
                        )
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .padding(.top, 4)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Models Tab

private struct ModelsTabView: View {
    let coordinator: DictationCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if case .loadingModel(let progress) = coordinator.state {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(progress.statusText)
                            .font(.callout.weight(.medium))
                        ProgressView(value: progress.fraction)
                    }
                    .padding(12)
                    .background(Color.accentColor.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                ForEach(ModelOption.allCases) { model in
                    modelCard(model)
                }
            }
            .padding(16)
        }
        .id(coordinator.cacheRefreshToken)
    }

    private func modelCard(_ model: ModelOption) -> some View {
        let isSelected = coordinator.preferences.selectedModel == model
        let isActive = coordinator.activeModel == model
        let isCached = model.isCachedLocally
        let cachedBytes = model.cachedSizeBytes

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(model.displayName)
                    .font(.headline)

                if model.isStreaming {
                    badge("LIVE", color: .cyan)
                }
                if isActive {
                    badge("Active", color: .accentColor)
                }
                if isCached {
                    badge(
                        cachedBytes > 0
                            ? "Cached (\(ByteCountFormatter.string(fromByteCount: cachedBytes, countStyle: .file)))"
                            : "Cached",
                        color: .green
                    )
                } else {
                    badge(model.sizeEstimate, color: .secondary)
                }

                Spacer()

                if isCached && !isActive {
                    Button("Clear Cache", role: .destructive) {
                        coordinator.clearModelCache(model)
                    }
                    .controlSize(.small)
                }

                Button(isActive ? "Active" : (isCached ? "Use" : "Download & Use")) {
                    coordinator.selectModel(model)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSelected && isActive)
            }

            Text(model.detailSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.07)
                : Color(nsColor: .controlBackgroundColor)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07),
                    lineWidth: 1
                )
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - General Tab

private struct GeneralTabView: View {
    @Bindable var coordinator: DictationCoordinator
    @State private var launchAtLogin = LoginItemManager.isEnabled

    var body: some View {
        Form {
            Section("Permissions") {
                HStack {
                    Label(
                        "Microphone",
                        systemImage: coordinator.permissions.microphone == .authorized
                            ? "checkmark.circle.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(
                        coordinator.permissions.microphone == .authorized ? .green : .orange
                    )
                    Spacer()
                    if coordinator.permissions.microphone == .authorized {
                        Text("Granted")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Grant Access") {
                            Task { _ = await coordinator.permissions.requestMicrophoneAccess() }
                        }
                        .controlSize(.small)
                    }
                }

                HStack {
                    Label(
                        "Accessibility (Keyboard Typing)",
                        systemImage: coordinator.permissions.accessibilityGranted
                            ? "checkmark.circle.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(
                        coordinator.permissions.accessibilityGranted ? .green : .orange
                    )
                    Spacer()
                    if coordinator.permissions.accessibilityGranted {
                        Text("Granted")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Open Settings") {
                            coordinator.permissions.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Dictation Behavior") {
                Picker("⌘⇧S Trigger Mode", selection: $coordinator.preferences.triggerMode) {
                    ForEach(TriggerMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Picker("Keyboard Output", selection: $coordinator.preferences.outputMode) {
                    ForEach(OutputMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Toggle("Play subtle start/stop sound effects", isOn: $coordinator.preferences.soundFeedbackEnabled)
                Toggle("Append trailing space after each dictation", isOn: $coordinator.preferences.appendTrailingSpace)
            }

            Section("Startup") {
                Toggle("Launch LipSync at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        if LoginItemManager.setEnabled(newValue) {
                            launchAtLogin = LoginItemManager.isEnabled
                        }
                    }
                ))
            }
        }
        .formStyle(.grouped)
        .onAppear {
            coordinator.permissions.refresh()
            launchAtLogin = LoginItemManager.isEnabled
        }
    }
}
