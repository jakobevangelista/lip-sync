import AppKit
import SwiftUI

/// Non-activating floating glass HUD panel that displays live mic levels, rolling streaming
/// partials (when using Parakeet Unified), and completion toasts without ever stealing focus.
@MainActor
public final class OverlayHUDController {
    private let panel: NonActivatingHUDPanel
    private let hostingView: NSHostingView<OverlayHUDView>

    public init(coordinator: DictationCoordinator) {
        let view = OverlayHUDView(coordinator: coordinator)
        self.hostingView = NSHostingView(rootView: view)

        let panel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = hostingView
        self.panel = panel
    }

    public func show() {
        hostingView.layoutSubtreeIfNeeded()
        reposition()
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        // Re-center once SwiftUI finishes updating intrinsic size for the new state.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            self?.hostingView.layoutSubtreeIfNeeded()
            self?.reposition()
        }
    }

    public func hide() {
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.panel.alphaValue <= 0.01 {
                    self.panel.orderOut(nil)
                }
            }
        })
    }

    private func reposition() {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let screen else { return }

        let fittingSize = hostingView.fittingSize
        let width = max(220, min(fittingSize.width + 8, 520))
        let height = max(44, min(fittingSize.height + 2, 110))
        let visible = screen.visibleFrame
        let originX = visible.midX - (width / 2)
        let originY = visible.minY + 34

        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
    }
}

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct OverlayHUDView: View {
    let coordinator: DictationCoordinator

    private var hasLivePreview: Bool {
        if case .listening = coordinator.state {
            return !coordinator.livePartialTranscript.isEmpty
        }
        return false
    }

    var body: some View {
        Group {
            switch coordinator.state {
            case .listening:
                listeningView
            case .transcribing:
                transcribingPill
            case .idle, .loadingModel:
                if let notice = coordinator.hudNotice {
                    noticePill(notice)
                } else {
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, hasLivePreview ? 11 : 10)
        .background(
            HUDVisualEffectBackground()
                .clipShape(RoundedRectangle(cornerRadius: hasLivePreview ? 16 : 24, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: hasLivePreview ? 16 : 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        .fixedSize()
    }

    private var listeningView: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 9, height: 9)
                    .shadow(color: .red.opacity(0.7), radius: 4)

                WaveformBarsView(levels: coordinator.levelHistory)
                    .frame(width: 82, height: 22)

                Text(formattedDuration(coordinator.elapsedSeconds))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)

                if coordinator.activeModel?.isStreaming == true {
                    Text("LIVE")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.cyan.opacity(0.2))
                        .foregroundStyle(.cyan)
                        .clipShape(Capsule())
                } else if coordinator.preferences.neuralDenoiseEnabled {
                    Text("VQE")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(Color.teal.opacity(0.22))
                        .foregroundStyle(.teal)
                        .clipShape(Capsule())
                }

                Text("⌘⇧S · Esc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Button {
                    coordinator.cancelDictation()
                    coordinator.openMainWindow(tab: .history)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Open LipSync History & Settings (⌥⌘⇧S)")
            }

            if !coordinator.livePartialTranscript.isEmpty {
                Text(rollingTail(coordinator.livePartialTranscript))
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(2)
                    .frame(maxWidth: 440, alignment: .leading)
            }
        }
    }

    private var transcribingPill: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(coordinator.activeModel?.isStreaming == true ? "Finalizing…" : "Transcribing…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
        }
    }

    private func noticePill(_ notice: HUDNotice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: iconName(for: notice.kind))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(iconColor(for: notice.kind))
            Text(notice.message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private func rollingTail(_ text: String, maxChars: Int = 110) -> String {
        guard text.count > maxChars else { return text }
        let start = text.index(text.endIndex, offsetBy: -maxChars)
        let tail = String(text[start...]).trimmingCharacters(in: .whitespaces)
        if let firstSpace = tail.firstIndex(of: " "), tail.distance(from: tail.startIndex, to: firstSpace) < 16 {
            return "…" + tail[firstSpace...]
        }
        return "…" + tail
    }

    private func iconName(for kind: HUDNotice.Kind) -> String {
        switch kind {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private func iconColor(for kind: HUDNotice.Kind) -> Color {
        switch kind {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct WaveformBarsView: View {
    let levels: [Float]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(Color.primary.opacity(0.85))
                    .frame(width: 3, height: max(4, CGFloat(level) * 22))
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
    }
}

private struct HUDVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
