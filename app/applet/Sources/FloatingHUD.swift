import AppKit
import Observation
import SwiftUI

enum HUDState: Equatable {
    case hidden
    case recording
    case processing(stage: String)
}

@MainActor
@Observable
final class HUDViewModel {
    var state: HUDState = .hidden
    var mode: CleanupMode = .basic
    var levels: [CGFloat] = Array(repeating: 0.08, count: 18)

    func pushAudioLevel(_ rms: Float) {
        let clamped = CGFloat(min(max(rms, 0.06), 1.0))
        levels.removeFirst()
        levels.append(clamped)
    }

    func resetLevels() {
        levels = Array(repeating: 0.08, count: 18)
    }
}

private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingHUDController {
    let viewModel = HUDViewModel()
    private var panel: NonActivatingPanel?

    func showRecording(mode: CleanupMode) {
        viewModel.mode = mode
        viewModel.resetLevels()
        viewModel.state = .recording
        presentPanel()
    }

    func updateAudioLevel(_ rms: Float) {
        guard case .recording = viewModel.state else { return }
        viewModel.pushAudioLevel(rms)
    }

    func showProcessing(stage: String, mode: CleanupMode) {
        viewModel.mode = mode
        viewModel.state = .processing(stage: stage)
        presentPanel()
    }

    func hide() {
        viewModel.state = .hidden
        panel?.orderOut(nil)
    }

    private func presentPanel() {
        if panel == nil {
            createPanel()
        }
        guard let panel else { return }

        positionOnActiveScreen(panel)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                panel.animator().alphaValue = 1
            }
        }
    }

    private func createPanel() {
        let size = NSSize(width: 280, height: 48)
        let panel = NonActivatingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        let hostingView = NSHostingView(rootView: FloatingHUDView(viewModel: viewModel))
        hostingView.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hostingView

        self.panel = panel
    }

    private func positionOnActiveScreen(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main
        guard let screen = activeScreen else { return }

        let visible = screen.visibleFrame
        let panelSize = panel.frame.size
        let x = visible.midX - (panelSize.width / 2)
        let y = visible.minY + 36
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}

struct FloatingHUDView: View {
    let viewModel: HUDViewModel

    var body: some View {
        HStack(spacing: 12) {
            statusContent
                .frame(maxWidth: .infinity, alignment: .leading)

            modeBadge
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 280, height: 48)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.white.opacity(0.18), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusContent: some View {
        switch viewModel.state {
        case .hidden:
            EmptyView()

        case .recording:
            HStack(spacing: 8) {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)

                WaveformView(levels: viewModel.levels)
            }

        case .processing(let stage):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(stage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
    }

    private var modeBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: viewModel.mode == .basic ? "bolt.fill" : "sparkles")
                .font(.system(size: 9, weight: .semibold))
            Text(viewModel.mode.badgeLabel)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(viewModel.mode == .basic ? Color.secondary : Color.accentColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.primary.opacity(0.08), in: Capsule())
    }
}

private struct WaveformView: View {
    let levels: [CGFloat]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                let centerWeight = 1.0 - abs(CGFloat(index) - CGFloat(levels.count - 1) / 2.0) / CGFloat(levels.count)
                let height = max(4, min(24, level * 24 * (0.55 + 0.45 * centerWeight)))

                Capsule()
                    .fill(.primary.opacity(0.85))
                    .frame(width: 3, height: height)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 24)
    }
}
