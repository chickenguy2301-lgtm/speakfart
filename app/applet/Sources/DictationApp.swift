import Observation
import SwiftUI

@main
struct DictationApp: App {
    @State private var coordinator = DictationCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(coordinator: coordinator)
        } label: {
            Image(systemName: coordinator.isRecording ? "mic.fill" : "waveform")
        }

        Settings {
            SettingsView(coordinator: coordinator)
        }
    }
}

@MainActor
@Observable
final class DictationCoordinator {
    var hotkeyOption: HotkeyOption {
        didSet {
            UserDefaults.standard.set(hotkeyOption.rawValue, forKey: "hotkeyOption")
            hotkeyManager.selectedOption = hotkeyOption
        }
    }

    var cleanupMode: CleanupMode {
        didSet {
            UserDefaults.standard.set(cleanupMode.rawValue, forKey: "cleanupMode")
            if cleanupMode == .advanced && !textCleaner.isAdvancedModelReady {
                Task { try? await textCleaner.preloadAdvancedModel() }
            }
        }
    }

    private(set) var isRecording = false
    private(set) var lastTranscript: String = ""
    private(set) var lastError: String?
    private(set) var accessibilityGranted = HotkeyManager.hasAccessibilityPermission(prompt: false)

    let audioPipeline = AudioPipeline()
    let textCleaner = TextCleaner()
    private let hud = FloatingHUDController()
    private let hotkeyManager: HotkeyManager
    private var rmsObserverTask: Task<Void, Never>?

    init() {
        let savedHotkey = UserDefaults.standard.string(forKey: "hotkeyOption")
            .flatMap(HotkeyOption.init(rawValue:)) ?? .rightOption
        let savedMode = UserDefaults.standard.string(forKey: "cleanupMode")
            .flatMap(CleanupMode.init(rawValue:)) ?? .basic

        self.hotkeyOption = savedHotkey
        self.cleanupMode = savedMode
        self.hotkeyManager = HotkeyManager(selectedOption: savedHotkey)

        configureHotkeys()
        bootstrap()
    }

    func requestAccessibilityPermission() {
        accessibilityGranted = HotkeyManager.hasAccessibilityPermission(prompt: true)
        if accessibilityGranted {
            _ = hotkeyManager.start()
        }
    }

    private func bootstrap() {
        _ = hotkeyManager.start()
        Task {
            do {
                try await audioPipeline.loadModel()
                if cleanupMode == .advanced {
                    try await textCleaner.preloadAdvancedModel()
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func configureHotkeys() {
        hotkeyManager.onKeyDown = { [weak self] in
            self?.beginDictation()
        }
        hotkeyManager.onKeyUp = { [weak self] in
            self?.finishDictation()
        }
    }

    private func beginDictation() {
        guard !isRecording else { return }
        lastError = nil

        Task {
            do {
                try await audioPipeline.startRecording()
                isRecording = true
                hud.showRecording(mode: cleanupMode)
                startObservingRMS()
            } catch {
                isRecording = false
                lastError = error.localizedDescription
                hud.hide()
            }
        }
    }

    private func finishDictation() {
        guard isRecording else { return }
        isRecording = false
        rmsObserverTask?.cancel()
        rmsObserverTask = nil

        Task {
            hud.showProcessing(stage: "Transcribing…", mode: cleanupMode)
            do {
                let raw = try await audioPipeline.stopRecordingAndTranscribe()
                guard !raw.isEmpty else {
                    hud.hide()
                    return
                }

                if cleanupMode == .advanced {
                    hud.showProcessing(stage: "Polishing…", mode: cleanupMode)
                }

                let cleaned = await textCleaner.clean(raw, mode: cleanupMode)
                lastTranscript = cleaned
                hud.hide()

                try await PasteInjector.copyAndPaste(cleaned)
            } catch {
                hud.hide()
                if case AudioPipeline.PipelineError.audioTooShort = error {
                    return
                }
                lastError = error.localizedDescription
            }
        }
    }

    private func startObservingRMS() {
        rmsObserverTask?.cancel()
        rmsObserverTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording else { break }
                self.hud.updateAudioLevel(self.audioPipeline.currentRMSLevel)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }
}

struct MenuBarContentView: View {
    @Bindable var coordinator: DictationCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(coordinator.audioPipeline.isModelReady ? "WhisperKit: Ready (large-v3-turbo)" : "WhisperKit: Loading…")
                .font(.caption)
                .foregroundStyle(.secondary)

            if coordinator.cleanupMode == .advanced {
                Text(coordinator.textCleaner.isAdvancedModelReady
                     ? "MLX LLM: Ready (Llama-3.2-3B-4bit)"
                     : "MLX LLM: \(Int(coordinator.textCleaner.modelLoadProgress * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Picker("Cleanup Mode", selection: $coordinator.cleanupMode) {
                ForEach(CleanupMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            if !coordinator.accessibilityGranted {
                Button("Grant Accessibility Permission…") {
                    coordinator.requestAccessibilityPermission()
                }
            }

            if !coordinator.lastTranscript.isEmpty {
                Button("Copy Last Transcript") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(coordinator.lastTranscript, forType: .string)
                }
            }

            if let error = coordinator.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            Divider()

            SettingsLink {
                Text("Settings…")
            }
            .keyboardShortcut(",", modifiers: .command)

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}

struct SettingsView: View {
    @Bindable var coordinator: DictationCoordinator

    var body: some View {
        Form {
            Section("Push-to-Talk Hotkey") {
                Picker("Hold Modifier Key", selection: $coordinator.hotkeyOption) {
                    ForEach(HotkeyOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Text Cleanup") {
                Picker("Cleanup Mode", selection: $coordinator.cleanupMode) {
                    ForEach(CleanupMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Permissions") {
                LabeledContent("Accessibility") {
                    if coordinator.accessibilityGranted {
                        Label("Granted", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button("Request Access") {
                            coordinator.requestAccessibilityPermission()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 400, height: 320)
        .padding()
    }
}
