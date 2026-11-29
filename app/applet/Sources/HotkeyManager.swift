import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum HotkeyOption: String, CaseIterable, Identifiable, Codable {
    case rightOption
    case rightCommand
    case control
    case fn

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rightOption: return "Right Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        case .control: return "Control (⌃)"
        case .fn: return "Fn / Globe (🌐)"
        }
    }

    var flagMask: CGEventFlags {
        switch self {
        case .rightOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .control: return .maskControl
        case .fn: return .maskSecondaryFn
        }
    }

    func matchesKeyCode(_ keyCode: Int64) -> Bool {
        switch self {
        case .rightOption:
            return keyCode == Int64(kVK_RightOption)
        case .rightCommand:
            return keyCode == Int64(kVK_RightCommand)
        case .control:
            return keyCode == Int64(kVK_Control) || keyCode == Int64(kVK_RightControl)
        case .fn:
            return keyCode == Int64(kVK_Function)
        }
    }
}

final class HotkeyManager {
    var selectedOption: HotkeyOption {
        didSet {
            if isPressed {
                isPressed = false
                onKeyUp?()
            }
        }
    }

    var onKeyDown: (() -> Void)?
    var onKeyUp: (() -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isPressed = false

    init(selectedOption: HotkeyOption = .rightOption) {
        self.selectedOption = selectedOption
    }

    deinit {
        stop()
    }

    static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    func start() -> Bool {
        guard eventTap == nil else { return true }

        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
                manager.handleEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isPressed = false
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        guard type == .flagsChanged else { return }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let flagActive = flags.contains(selectedOption.flagMask)

        if !isPressed && selectedOption.matchesKeyCode(keyCode) && flagActive {
            isPressed = true
            DispatchQueue.main.async { [weak self] in
                self?.onKeyDown?()
            }
        } else if isPressed && !flagActive {
            isPressed = false
            DispatchQueue.main.async { [weak self] in
                self?.onKeyUp?()
            }
        }
    }
}
