import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum PasteInjector {
    enum InjectionError: LocalizedError {
        case accessibilityDenied
        case eventCreationFailed

        var errorDescription: String? {
            switch self {
            case .accessibilityDenied:
                return "Accessibility permission is required to paste text automatically."
            case .eventCreationFailed:
                return "Failed to construct synthetic Cmd+V CGEvent."
            }
        }
    }

    @MainActor
    static func copyAndPaste(_ text: String) async throws {
        guard !text.isEmpty else { return }
        guard AXIsProcessTrusted() else {
            throw InjectionError.accessibilityDenied
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        try await Task.sleep(for: .milliseconds(50))

        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            throw InjectionError.eventCreationFailed
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
