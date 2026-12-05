#include "autotype_window.h"

#include <windows.h>

#include <flutter/encodable_value.h>
#include <flutter/binary_messenger.h>

#include <string>

namespace {

const wchar_t kClassName[] = L"KeeStoneAutoTypeWindow";

// Messages sent from WndProc into the channel.
const char kMethodHotkeyPressed[] = "hotkeyPressed";

INPUT KeyInput(WORD vk, DWORD flags = 0, WORD scan = 0) {
  INPUT input = {};
  input.type = INPUT_KEYBOARD;
  input.ki.wVk = vk;
  input.ki.wScan = scan;
  input.ki.dwFlags = flags;
  return input;
}

bool KeyDown(int vk) {
  return (GetAsyncKeyState(vk) & 0x8000) != 0;
}

WORD VirtualKeyForName(const std::string& key) {
  if (key == "tab") return VK_TAB;
  if (key == "enter") return VK_RETURN;
  if (key == "space") return VK_SPACE;
  if (key == "up") return VK_UP;
  if (key == "down") return VK_DOWN;
  if (key == "left") return VK_LEFT;
  if (key == "right") return VK_RIGHT;
  if (key == "home") return VK_HOME;
  if (key == "end") return VK_END;
  if (key == "insert") return VK_INSERT;
  if (key == "delete") return VK_DELETE;
  if (key == "backspace") return VK_BACK;
  if (key == "escape") return VK_ESCAPE;
  if (key == "pgup") return VK_PRIOR;
  if (key == "pgdn") return VK_NEXT;
  if (key == "add") return VK_ADD;
  if (key == "subtract") return VK_SUBTRACT;
  if (key == "multiply") return VK_MULTIPLY;
  if (key == "divide") return VK_DIVIDE;
  if (key == "capslock") return VK_CAPITAL;
  return 0;
}

AutoTypeWindow* g_instance = nullptr;

}  // namespace

bool AutoTypeWindow::Initialize(flutter::BinaryMessenger* messenger,
                                HWND picker) {
  if (g_instance != nullptr) return true;
  g_instance = new AutoTypeWindow();
  g_instance->picker_ = picker;

  HINSTANCE instance = GetModuleHandle(nullptr);

  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(WNDCLASSEXW);
  wc.lpfnWndProc = AutoTypeWindow::WndProc;
  wc.hInstance = instance;
  wc.lpszClassName = kClassName;
  RegisterClassExW(&wc);

  g_instance->hwnd_ =
      CreateWindowExW(0, kClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                      nullptr, instance, nullptr);
  if (g_instance->hwnd_ == nullptr) {
    Shutdown();
    return false;
  }

  g_instance->channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "keestone/autotype",
          &flutter::StandardMethodCodec::GetInstance());
  g_instance->channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
                 std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                     result) {
        g_instance->HandleMethodCall(call, std::move(result));
      });

  return true;
}

void AutoTypeWindow::Shutdown() {
  if (g_instance == nullptr) return;
  if (g_instance->channel_) g_instance->channel_->SetMethodCallHandler(nullptr);
  if (g_instance->hotkey_id_) UnregisterHotKey(g_instance->hwnd_, g_instance->hotkey_id_);
  if (g_instance->hwnd_) DestroyWindow(g_instance->hwnd_);
  delete g_instance;
  g_instance = nullptr;
}

LRESULT CALLBACK AutoTypeWindow::WndProc(HWND hwnd, UINT message,
                                         WPARAM wParam, LPARAM lParam) {
  if (message == WM_HOTKEY && g_instance != nullptr &&
      g_instance->hotkey_id_ != 0 &&
      wParam == static_cast<WPARAM>(g_instance->hotkey_id_) &&
      HIWORD(lParam) == g_instance->hotkey_key_ &&
      LOWORD(lParam) == (g_instance->hotkey_modifiers_ & ~MOD_NOREPEAT) &&
      g_instance->channel_ != nullptr) {
    auto& state = *g_instance;
    if (!state.claimed_) {
      state.target_ = GetForegroundWindow();
      state.target_process_ = 0;
      GetWindowThreadProcessId(state.target_, &state.target_process_);
      state.channel_->InvokeMethod(
          kMethodHotkeyPressed,
          std::make_unique<flutter::EncodableValue>(++state.request_id_));
    }
    return 0;
  }
  return DefWindowProc(hwnd, message, wParam, lParam);
}

void AutoTypeWindow::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "setHotkey") {
    result->Success(flutter::EncodableValue(SetHotkey(call.arguments())));
    return;
  }

  if (method == "claimTarget") {
    const auto* id = std::get_if<int64_t>(call.arguments());
    const auto* small_id = std::get_if<int32_t>(call.arguments());
    const bool matches = (id && *id == request_id_) ||
                         (small_id && *small_id == request_id_);
    const bool claimed = matches && !claimed_ && TargetExists();
    if (claimed) claimed_ = true;
    result->Success(flutter::EncodableValue(claimed));
    return;
  }
  if (method == "endSession") {
    claimed_ = false;
    target_ = nullptr;
    target_process_ = 0;
    result->Success();
    return;
  }
  if (method == "focusPicker" || method == "restoreTarget") {
    if (claimed_) {
      HWND window = method == "focusPicker" ? picker_ : target_;
      if ((method == "focusPicker" || TargetExists()) &&
          GetForegroundWindow() != window) {
        SetForegroundWindow(window);
      }
    }
    result->Success();
    return;
  }
  if (method == "targetReady") {
    result->Success(flutter::EncodableValue(TargetReady()));
    return;
  }

  if (method != "typeText" && method != "pressKey" && method != "clearField") {
    result->NotImplemented();
    return;
  }
  if (!TargetReady()) {
    result->Error("target_unavailable");
    return;
  }

  bool sent;
  if (method == "typeText") {
    const auto* args = std::get_if<std::string>(call.arguments());
    if (args == nullptr) {
      result->Error("bad_args", "Expected a string argument.");
      return;
    }
    sent = TypeText(*args);
  } else if (method == "pressKey") {
    const auto* args = std::get_if<std::string>(call.arguments());
    if (args == nullptr) {
      result->Error("bad_args", "Expected a string argument.");
      return;
    }
    WORD key = VirtualKeyForName(*args);
    INPUT inputs[] = {KeyInput(key), KeyInput(key, KEYEVENTF_KEYUP)};
    sent = key != 0 && SendInput(2, inputs, sizeof(INPUT)) == 2;
  } else {
    INPUT inputs[] = {KeyInput(VK_CONTROL), KeyInput('A'),
                      KeyInput('A', KEYEVENTF_KEYUP),
                      KeyInput(VK_CONTROL, KEYEVENTF_KEYUP), KeyInput(VK_DELETE),
                      KeyInput(VK_DELETE, KEYEVENTF_KEYUP)};
    sent = SendInput(6, inputs, sizeof(INPUT)) == 6;
  }
  if (sent) {
    result->Success();
  } else {
    result->Error(TargetReady() ? "input_failed" : "target_unavailable");
  }
}

bool AutoTypeWindow::SetHotkey(const flutter::EncodableValue* arguments) {
  if (!arguments || arguments->IsNull()) {
    if (hotkey_id_ && !UnregisterHotKey(hwnd_, hotkey_id_)) return false;
    hotkey_id_ = 0;
    return true;
  }
  const auto* values = std::get_if<flutter::EncodableList>(arguments);
  if (!values || values->size() != 2) return false;
  const auto* name = std::get_if<std::string>(&(*values)[0]);
  const auto* mask = std::get_if<int32_t>(&(*values)[1]);
  if (!name || !mask || *mask < 0 || *mask > 15 || !(*mask & 11)) return false;

  UINT key = 0;
  if (name->size() == 1) {
    const char ch = (*name)[0];
    if ((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) key = ch;
  }
  for (UINT index = 1; !key && index <= 12; ++index) {
    if (*name == "F" + std::to_string(index)) key = VK_F1 + index - 1;
  }
  if (!key) return false;

  const UINT modifiers = MOD_NOREPEAT | ((*mask & 1) ? MOD_CONTROL : 0) |
      ((*mask & 2) ? MOD_ALT : 0) | ((*mask & 4) ? MOD_SHIFT : 0) |
      ((*mask & 8) ? MOD_WIN : 0);
  if (hotkey_id_ && key == hotkey_key_ && modifiers == hotkey_modifiers_) return true;
  const int id = hotkey_id_ == 1 ? 2 : 1;
  if (!RegisterHotKey(hwnd_, id, modifiers, key)) return false;
  if (hotkey_id_ && !UnregisterHotKey(hwnd_, hotkey_id_)) {
    UnregisterHotKey(hwnd_, id);
    return false;
  }
  hotkey_id_ = id;
  hotkey_key_ = key;
  hotkey_modifiers_ = modifiers;
  return true;
}

bool AutoTypeWindow::TargetExists() const {
  if (target_ == nullptr || target_process_ == 0 ||
      target_process_ == GetCurrentProcessId() || !IsWindow(target_)) {
    return false;
  }
  DWORD process = 0;
  GetWindowThreadProcessId(target_, &process);
  return process == target_process_;
}

bool AutoTypeWindow::TargetReady() const {
  return claimed_ && TargetExists() && GetForegroundWindow() == target_ &&
         !KeyDown(VK_CONTROL) && !KeyDown(VK_MENU) && !KeyDown(VK_SHIFT) &&
         !KeyDown(VK_LWIN) && !KeyDown(VK_RWIN) &&
         (!hotkey_id_ || !KeyDown(hotkey_key_));
}

bool AutoTypeWindow::TypeText(const std::string& text) {
  if (text.empty()) return true;
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        text.data(), static_cast<int>(text.size()),
                                        nullptr, 0);
  if (length <= 0) return false;
  std::wstring wide(length, L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                           static_cast<int>(text.size()), wide.data(), length)) {
    return false;
  }
  for (const wchar_t ch : wide) {
    if (!TargetReady()) return false;
    const WORD scan = static_cast<WORD>(ch);
    INPUT inputs[] = {KeyInput(0, KEYEVENTF_UNICODE, scan),
                      KeyInput(0, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP, scan)};
    if (SendInput(2, inputs, sizeof(INPUT)) != 2) return false;
  }
  return true;
}
