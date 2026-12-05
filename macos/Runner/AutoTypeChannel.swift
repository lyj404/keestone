import Cocoa
import Carbon.HIToolbox
import FlutterMacOS

// Registers the "keestone/autotype" method channel on macOS.
//
// Carbon registers the chosen hotkey and Core Graphics posts keyboard events.
enum AutoTypeChannel {
  private struct Target {
    let application: NSRunningApplication
    let window: CGWindowID
  }
  private static var hotkeyRef: EventHotKeyRef?
  private static var hotkeyID: UInt32 = 0
  private static var hotkeyKey: UInt32 = 0
  private static var hotkeyModifiers: UInt32 = 0
  private static var hotkeyHandlerInstalled = false
  private static var channel: FlutterMethodChannel?
  private static weak var picker: NSWindow?
  private static var requestID: Int64 = 0
  private static var pending: Target?
  private static var target: Target?

  static func register(with messenger: FlutterBinaryMessenger, picker: NSWindow) {
    self.picker = picker
    channel = FlutterMethodChannel(name: "keestone/autotype", binaryMessenger: messenger)
    channel?.setMethodCallHandler { call, result in
      switch call.method {
      case "setHotkey":
        result(setHotkey(call.arguments))
      case "requestInputPermission":
        result(CGPreflightPostEventAccess() || CGRequestPostEventAccess())
      case "claimTarget":
        guard let id = call.arguments as? NSNumber, id.int64Value == requestID,
              target == nil, let pending, !pending.application.isTerminated else {
          result(false)
          return
        }
        guard CGPreflightPostEventAccess() else {
          result(FlutterError(code: "input_permission", message: nil, details: nil))
          return
        }
        target = pending
        self.pending = nil
        result(true)
      case "focusPicker":
        if target != nil {
          if #available(macOS 14.0, *) {
            NSApp.activate()
          } else {
            NSApp.activate(ignoringOtherApps: true)
          }
          self.picker?.makeKeyAndOrderFront(nil)
        }
        result(nil)
      case "restoreTarget":
        if let application = target?.application, !application.isTerminated, !application.isActive {
          if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: application)
            _ = application.activate(from: .current, options: [])
          } else {
            _ = application.activate(options: [.activateIgnoringOtherApps])
          }
        }
        result(nil)
      case "targetReady":
        result(targetReady())
      case "endSession":
        target = nil
        pending = nil
        result(nil)
      case "typeText":
        guard let text = call.arguments as? String else {
          result(FlutterError(code: "bad_args", message: "Expected string", details: nil))
          return
        }
        perform(result) { typeText(text, target: $0) }
      case "pressKey":
        guard let key = call.arguments as? String else {
          result(FlutterError(code: "bad_args", message: "Expected string", details: nil))
          return
        }
        perform(result) { pressNamedKey(key, target: $0) }
      case "clearField":
        perform(result) { clearField(target: $0) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    installHotkeyHandler()
  }

  // MARK: - Hotkey (Carbon)

  private static let letterAndDigitKeys = [
    kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
    kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
    kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
    kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
    kVK_ANSI_Y, kVK_ANSI_Z, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
    kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0,
  ]
  private static let functionKeys = [
    kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
    kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
  ]

  private static func setHotkey(_ arguments: Any?) -> Bool {
    if arguments == nil || arguments is NSNull {
      if let hotkeyRef, UnregisterEventHotKey(hotkeyRef) != noErr { return false }
      hotkeyRef = nil
      hotkeyID = 0
      return true
    }
    guard hotkeyHandlerInstalled, let values = arguments as? [Any], values.count == 2,
          let name = values[0] as? String, let mask = values[1] as? Int,
          (0...15).contains(mask), mask & 11 != 0 else { return false }
    let key: UInt32
    if name.count == 1, let character = name.first,
       let index = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890").firstIndex(of: character) {
      key = UInt32(letterAndDigitKeys[index])
    } else if name.hasPrefix("F"), let index = Int(name.dropFirst()), (1...12).contains(index) {
      key = UInt32(functionKeys[index - 1])
    } else {
      return false
    }
    let modifiers = UInt32((mask & 1 != 0 ? controlKey : 0) |
                           (mask & 2 != 0 ? optionKey : 0) |
                           (mask & 4 != 0 ? shiftKey : 0) |
                           (mask & 8 != 0 ? cmdKey : 0))
    if hotkeyRef != nil, hotkeyKey == key, hotkeyModifiers == modifiers { return true }
    let id: UInt32 = hotkeyID == 1 ? 2 : 1
    var replacement: EventHotKeyRef?
    let status = RegisterEventHotKey(
      key, modifiers, EventHotKeyID(signature: OSType(0x4B53544E), id: id),
      GetApplicationEventTarget(),
      0,
      &replacement)
    guard status == noErr, let replacement else { return false }
    if let hotkeyRef, UnregisterEventHotKey(hotkeyRef) != noErr {
      UnregisterEventHotKey(replacement)
      return false
    }
    hotkeyRef = replacement
    hotkeyID = id
    hotkeyKey = key
    hotkeyModifiers = modifiers
    return true
  }

  private static func installHotkeyHandler() {
    var eventType = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed))
    hotkeyHandlerInstalled = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ -> OSStatus in
        var id = EventHotKeyID()
        guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                EventParamType(typeEventHotKeyID), nil,
                                ByteCount(MemoryLayout<EventHotKeyID>.size), nil, &id) == noErr,
              id.signature == OSType(0x4B53544E), AutoTypeChannel.hotkeyID != 0,
              id.id == AutoTypeChannel.hotkeyID else {
          return OSStatus(eventNotHandledErr)
        }
        AutoTypeChannel.captureTarget()
        return noErr
      },
      1, &eventType, nil, nil) == noErr
  }

  private static func captureTarget() {
    guard target == nil else { return }
    pending = nil
    if let app = NSWorkspace.shared.frontmostApplication,
       app.processIdentifier != NSRunningApplication.current.processIdentifier,
       let window = frontWindow(of: app.processIdentifier) {
      pending = Target(application: app, window: window)
    }
    requestID += 1
    channel?.invokeMethod("hotkeyPressed", arguments: requestID)
  }

  private static func frontWindow(of pid: pid_t) -> CGWindowID? {
    // Window IDs, owners and layers are sufficient. Titles require additional
    // access on some macOS versions and are never used for AutoType.
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                             kCGNullWindowID) as? [[String: Any]]
    return windows?.first {
      ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid &&
      ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
    }.flatMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
  }

  private static func targetReady() -> Bool {
    guard let target, !target.application.isTerminated else { return false }
    let pid = target.application.processIdentifier
    let flags = CGEventSource.flagsState(.hidSystemState)
    let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
    return flags.intersection(modifiers).isEmpty &&
      (hotkeyID == 0 || !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(hotkeyKey))) &&
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
      frontWindow(of: pid) == target.window
  }

  private static func perform(_ result: FlutterResult, action: (Target) -> Bool) {
    guard CGPreflightPostEventAccess() else {
      result(FlutterError(code: "input_permission", message: nil, details: nil))
      return
    }
    guard let target, targetReady() else {
      result(FlutterError(code: "target_unavailable", message: nil, details: nil))
      return
    }
    if action(target) {
      result(nil)
    } else {
      result(FlutterError(code: targetReady() ? "input_failed" : "target_unavailable",
                          message: nil, details: nil))
    }
  }

  // MARK: - Typing

  private static func pressKeyCode(_ keyCode: CGKeyCode, flags: CGEventFlags = [],
                                   text: [UInt16] = [], target: Target) -> Bool {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
    else { return false }
    let pid = target.application.processIdentifier
    for event in [down, up] {
      event.flags = flags
      if !text.isEmpty {
        text.withUnsafeBufferPointer {
          event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
        }
      }
      event.postToPid(pid)
    }
    return true
  }

  private static func typeText(_ text: String, target: Target) -> Bool {
    for scalar in text.unicodeScalars {
      guard targetReady(),
            pressKeyCode(0, text: Array(String(scalar).utf16), target: target) else { return false }
    }
    return true
  }

  private static func pressNamedKey(_ key: String, target: Target) -> Bool {
    let map: [String: (CGKeyCode, CGEventFlags)] = [
      "tab": (48, []),
      "enter": (36, []),
      "space": (49, []),
      "up": (126, []),
      "down": (125, []),
      "left": (123, []),
      "right": (124, []),
      "home": (115, []),
      "end": (119, []),
      "insert": (114, []),
      "delete": (117, []),
      "backspace": (51, []),
      "escape": (53, []),
      "pgup": (116, []),
      "pgdn": (121, []),
      "add": (CGKeyCode(kVK_ANSI_KeypadPlus), []),
      "subtract": (CGKeyCode(kVK_ANSI_KeypadMinus), []),
      "multiply": (CGKeyCode(kVK_ANSI_KeypadMultiply), []),
      "divide": (CGKeyCode(kVK_ANSI_KeypadDivide), []),
      "capslock": (CGKeyCode(kVK_CapsLock), []),
    ]
    guard let (code, flags) = map[key] else { return false }
    return pressKeyCode(code, flags: flags, target: target)
  }

  private static func clearField(target: Target) -> Bool {
    pressKeyCode(0, flags: [.maskCommand], target: target) &&
      targetReady() && pressKeyCode(117, target: target)
  }
}
