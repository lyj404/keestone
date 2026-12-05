#include "autotype_window.h"

#include <windows.h>
#include <dwmapi.h>

#include <flutter/encodable_value.h>
#include <flutter/binary_messenger.h>
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <algorithm>
#include <optional>
#include <string>
#include <variant>

namespace {

const wchar_t kClassName[] = L"KeeStoneAutoTypeWindow";
const wchar_t kPickerClassName[] = L"KeeStoneAutoTypePicker";
constexpr UINT kPickerFrameMessage = WM_APP + 1;
constexpr UINT kPickerFinishMessage = WM_APP + 2;
constexpr UINT kPickerWarmupMessage = WM_APP + 3;
constexpr DWORD kPickerStyle = WS_POPUP | WS_BORDER | WS_SYSMENU;
constexpr DWORD kPickerExStyle = WS_EX_TOOLWINDOW | WS_EX_TOPMOST;
constexpr UINT_PTR kPickerStartupTimer = 1;
constexpr UINT_PTR kPickerActivationTimer = 2;

std::wstring WideString(const std::string& value) {
  if (value.empty()) return {};
  const int length = MultiByteToWideChar(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0);
  std::wstring wide(length, L'\0');
  if (length > 0) {
    MultiByteToWideChar(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                        wide.data(), length);
  }
  return wide;
}

// Messages sent from WndProc into the channel.
const char kMethodHotkeyPressed[] = "hotkeyPressed";
const char kMethodPickerActivity[] = "pickerActivity";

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

class AutoTypeWindow::Picker {
 public:
  using Value = flutter::EncodableValue;
  using Result = flutter::MethodResult<Value>;

  bool IsOpen() const { return result_ != nullptr; }

  void Show(HWND target, const Value* arguments, std::unique_ptr<Result> result) {
    const auto* data =
        arguments ? std::get_if<flutter::EncodableMap>(arguments) : nullptr;
    if (!data) {
      result->Error("bad_args");
      return;
    }
    const auto field = [data](const char* key) -> const Value* {
      const auto it = data->find(Value(key));
      return it == data->end() ? nullptr : &it->second;
    };
    for (const char* key : {"title", "search", "noResults", "cancel", "hotkey",
                            "locale", "fontLanguage", "seed"}) {
      const auto* value = field(key);
      if (!value || !std::holds_alternative<std::string>(*value)) {
        result->Error("bad_args");
        return;
      }
    }
    const auto* dark_value = field("dark");
    const auto* entries_value = field("entries");
    const auto* dark = dark_value ? std::get_if<bool>(dark_value) : nullptr;
    const auto* entries =
        entries_value ? std::get_if<flutter::EncodableList>(entries_value) : nullptr;
    if (!dark || !entries) {
      result->Error("bad_args");
      return;
    }
    for (const auto& entry : *entries) {
      const auto* row = std::get_if<flutter::EncodableList>(&entry);
      if (!row || row->size() != 2 ||
          !std::holds_alternative<std::string>((*row)[0]) ||
          !std::holds_alternative<std::string>((*row)[1])) {
        result->Error("bad_args");
        return;
      }
    }

    MONITORINFO monitor = {};
    monitor.cbSize = sizeof(monitor);
    const HMONITOR target_monitor = MonitorFromWindow(target, MONITOR_DEFAULTTONEAREST);
    if (!GetMonitorInfoW(target_monitor, &monitor)) {
      result->Error("target_unavailable");
      return;
    }
    if (!WarmUp()) {
      result->Error("internal_error");
      return;
    }
    result_ = std::move(result);
    data_ = *arguments;
    entry_count_ = entries->size();
    ++generation_;

    const auto title = WideString(std::get<std::string>(*field("title")));
    SetWindowTextW(window_, title.c_str());
    const BOOL dark_caption = *dark ? TRUE : FALSE;
    constexpr DWORD kImmersiveDarkMode = 20;
    constexpr DWORD kImmersiveDarkModeBefore20H1 = 19;
    if (FAILED(DwmSetWindowAttribute(window_, kImmersiveDarkMode, &dark_caption,
                                     sizeof(dark_caption)))) {
      DwmSetWindowAttribute(window_, kImmersiveDarkModeBefore20H1, &dark_caption,
                            sizeof(dark_caption));
    }

    const RECT work = monitor.rcWork;
    if (MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST) != target_monitor) {
      SetWindowPos(window_, nullptr, work.left, work.top, 0, 0,
                   SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    }
    const UINT dpi = GetDpiForWindow(window_);
    const auto scale = [dpi](int value) { return MulDiv(value, dpi, 96); };
    RECT frame{0, 0, scale(460), scale(448)};
    AdjustWindowRectExForDpi(&frame, kPickerStyle, FALSE, kPickerExStyle, dpi);
    const int width = std::min(frame.right - frame.left, work.right - work.left);
    const int height = std::min(frame.bottom - frame.top, work.bottom - work.top);
    SetWindowPos(window_, nullptr, work.left + (work.right - work.left - width) / 2,
                 work.top + (work.bottom - work.top - height) / 2, width, height,
                 SWP_NOZORDER | SWP_NOACTIVATE);

    if (!SetTimer(window_, kPickerStartupTimer, 8000, nullptr)) {
      RequestFinish(std::nullopt, "internal_error");
      return;
    }
    PresentIfReady();
  }

  bool WarmUp() {
    if (window_) return true;
    window_ = CreateWindowExW(kPickerExStyle, kPickerClassName, L"",
                              kPickerStyle, 0, 0, 460, 420, nullptr, nullptr,
                              GetModuleHandle(nullptr), this);
    if (!window_) return false;

    RECT client{};
    GetClientRect(window_, &client);
    flutter::DartProject project(L"data");
    project.set_dart_entrypoint("autoTypePickerMain");
    controller_ = std::make_unique<flutter::FlutterViewController>(
        client.right, client.bottom, project);
    if (!controller_->engine() || !controller_->view()) {
      DestroyHost();
      return false;
    }
    child_ = controller_->view()->GetNativeWindow();
    SetParent(child_, window_);
    if (GetParent(child_) != window_) {
      DestroyHost();
      return false;
    }
    MoveWindow(child_, 0, 0, client.right, client.bottom, FALSE);
    ShowWindow(child_, SW_SHOWNA);

    channel_ = std::make_unique<flutter::MethodChannel<Value>>(
        controller_->engine()->messenger(), "keestone/autotype_picker",
        &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<Value>& call, std::unique_ptr<Result> reply) {
          HandleMethodCall(call, std::move(reply));
        });
    if (!SetTimer(window_, kPickerStartupTimer, 8000, nullptr)) {
      DestroyHost();
      return false;
    }
    return true;
  }

  void ReportActivity(const MSG& message) const {
    if (!visible_ || closing_ ||
        (message.hwnd != window_ && !IsChild(window_, message.hwnd))) {
      return;
    }
    switch (message.message) {
      case WM_KEYDOWN:
      case WM_SYSKEYDOWN:
      case WM_LBUTTONDOWN:
      case WM_MBUTTONDOWN:
      case WM_RBUTTONDOWN:
      case WM_XBUTTONDOWN:
      case WM_NCLBUTTONDOWN:
      case WM_MOUSEWHEEL:
      case WM_MOUSEHWHEEL:
        g_instance->channel_->InvokeMethod(kMethodPickerActivity, nullptr);
        break;
    }
  }

  void ShowFrame(WPARAM generation) {
    if (generation != generation_ || !IsOpen() || closing_ || visible_) return;
    activation_checks_left_ = 10;
    if (!SetTimer(window_, kPickerActivationTimer, 30, nullptr)) {
      RequestFinish(std::nullopt, "internal_error");
      return;
    }
    CheckActivation();
  }

  void CheckActivation() {
    if (!IsOpen() || closing_ || visible_) return;
    if (!g_instance->TargetExists()) {
      RequestFinish(std::nullopt, "target_unavailable");
      return;
    }
    if (!IsWindowVisible(window_)) {
      // Leave the shortcut's key-up messages with the original window.
      if (!g_instance->HotkeyReleased()) return;
      ShowWindow(window_, SW_SHOW);
    }
    const HWND foreground = GetForegroundWindow();
    if (foreground != window_) {
      if (activation_checks_left_ == 0 ||
          (foreground && foreground != g_instance->target_)) {
        RequestFinish(std::nullopt, "target_unavailable");
        return;
      }
      // Activation across input queues can complete after SetForegroundWindow returns.
      --activation_checks_left_;
      SetForegroundWindow(window_);
      return;
    }
    KillTimer(window_, kPickerStartupTimer);
    KillTimer(window_, kPickerActivationTimer);
    visible_ = true;
    SetFocus(child_);
    controller_->ForceRedraw();
  }

  void RequestFinish(std::optional<int> index = std::nullopt,
                     const char* error = nullptr) {
    if (!IsOpen() || closing_) return;
    closing_ = true;
    selected_ = index;
    error_ = error;
    ShowWindow(window_, SW_HIDE);
    KillTimer(window_, kPickerActivationTimer);
    data_.reset();
    entry_count_ = 0;

    if (session_sent_ && SetTimer(window_, kPickerStartupTimer, 1000, nullptr)) {
      channel_->InvokeMethod("clear", std::make_unique<Value>(SessionId()));
      return;
    }
    QueueFinish(session_sent_ || (!ready_ && error));
  }

  void FinishRequested(WPARAM generation, bool discard_host) {
    if (generation != generation_ || !closing_) return;
    if (discard_host) {
      DestroyHost();
    } else if (ready_) {
      KillTimer(window_, kPickerStartupTimer);
    }
    ResolveFinish();
  }

  void Shutdown() {
    DestroyHost();
    error_ = nullptr;
    selected_.reset();
    ResolveFinish();
  }

  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam) {
    if (message == WM_NCCREATE) {
      const auto* create = reinterpret_cast<const CREATESTRUCTW*>(lparam);
      SetWindowLongPtrW(window, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto* picker =
        reinterpret_cast<Picker*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    if (!picker) return DefWindowProcW(window, message, wparam, lparam);
    if (message == WM_CLOSE) {
      picker->RequestFinish();
      return 0;
    }
    if (message == WM_TIMER && wparam == kPickerStartupTimer) {
      picker->HandleTimeout();
      return 0;
    }
    if (message == WM_TIMER && wparam == kPickerActivationTimer) {
      picker->CheckActivation();
      return 0;
    }
    if (picker->controller_) {
      auto result =
          picker->controller_->HandleTopLevelWindowProc(window, message, wparam, lparam);
      if (result) return *result;
    }
    switch (message) {
      case WM_SIZE:
        if (picker->child_) {
          RECT client{};
          GetClientRect(window, &client);
          MoveWindow(picker->child_, 0, 0, client.right, client.bottom, TRUE);
        }
        return 0;
      case WM_DPICHANGED: {
        const auto* rect = reinterpret_cast<const RECT*>(lparam);
        SetWindowPos(window, nullptr, rect->left, rect->top,
                     rect->right - rect->left, rect->bottom - rect->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
      }
      case WM_ACTIVATE:
        if (LOWORD(wparam) != WA_INACTIVE && picker->child_) SetFocus(picker->child_);
        break;
      case WM_FONTCHANGE:
        if (picker->controller_) picker->controller_->engine()->ReloadSystemFonts();
        break;
    }
    return DefWindowProcW(window, message, wparam, lparam);
  }

 private:
  int64_t SessionId() const { return static_cast<int64_t>(generation_); }

  bool MatchesSession(const Value* value) const {
    if (!value) return false;
    if (const auto* id = std::get_if<int64_t>(value)) return *id == SessionId();
    const auto* id = std::get_if<int32_t>(value);
    return id && *id == SessionId();
  }

  void PresentIfReady() {
    if (!ready_ || !data_ || closing_) return;
    flutter::EncodableList payload;
    payload.emplace_back(SessionId());
    payload.push_back(std::move(*data_));
    data_.reset();
    session_sent_ = true;
    channel_->InvokeMethod("present", std::make_unique<Value>(std::move(payload)));
  }

  void QueueFinish(bool discard_host) {
    // A platform callback can still be on the picker engine's stack.
    PostMessageW(g_instance->hwnd_, kPickerFinishMessage, generation_,
                 discard_host ? 1 : 0);
  }

  void HandleTimeout() {
    KillTimer(window_, kPickerStartupTimer);
    if (closing_) {
      QueueFinish(true);
    } else if (IsOpen()) {
      RequestFinish(std::nullopt, "internal_error");
    } else if (!ready_) {
      DestroyHost();
    }
  }

  void DestroyHost() {
    if (channel_) channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
    child_ = nullptr;
    controller_.reset();
    if (window_) {
      KillTimer(window_, kPickerStartupTimer);
      KillTimer(window_, kPickerActivationTimer);
      DestroyWindow(window_);
      window_ = nullptr;
    }
    ready_ = false;
  }

  void ResolveFinish() {
    auto result = std::move(result_);
    data_.reset();
    entry_count_ = 0;
    session_sent_ = false;
    visible_ = false;
    closing_ = false;
    if (result) {
      if (error_) {
        result->Error(error_);
      } else if (selected_) {
        result->Success(Value(*selected_));
      } else {
        result->Success();
      }
    }
    error_ = nullptr;
    selected_.reset();
  }

  void HandleMethodCall(const flutter::MethodCall<Value>& call,
                        std::unique_ptr<Result> reply) {
    const auto& method = call.method_name();
    const Value* arguments = call.arguments();
    if (method == "ready" && !ready_) {
      ready_ = true;
      if (!IsOpen()) KillTimer(window_, kPickerStartupTimer);
      reply->Success();
      PresentIfReady();
      return;
    }
    if (method == "presented" && IsOpen() && session_sent_ && !closing_ &&
        MatchesSession(arguments)) {
      const HWND receiver = g_instance->hwnd_;
      controller_->engine()->SetNextFrameCallback([receiver, generation = generation_]() {
        PostMessageW(receiver, kPickerFrameMessage, generation, 0);
      });
      reply->Success();
      controller_->ForceRedraw();
      return;
    }
    if (method == "cleared" && closing_ && MatchesSession(arguments)) {
      KillTimer(window_, kPickerStartupTimer);
      reply->Success();
      QueueFinish(false);
      return;
    }
    if (method == "drag" && visible_ && !closing_ && MatchesSession(arguments) &&
        GetForegroundWindow() == window_) {
      POINT cursor{};
      if (GetCursorPos(&cursor)) {
        ReleaseCapture();
        PostMessageW(window_, WM_NCLBUTTONDOWN, HTCAPTION,
                     MAKELPARAM(cursor.x, cursor.y));
      }
      reply->Success();
      return;
    }
    if (method == "finish" && IsOpen() && !closing_ &&
        (visible_ || GetForegroundWindow() == window_)) {
      const auto* values = arguments ? std::get_if<flutter::EncodableList>(arguments) : nullptr;
      if (!values || values->size() != 2 || !MatchesSession(&(*values)[0])) {
        reply->Success();
        return;
      }
      const auto& value = (*values)[1];
      if (value.IsNull()) {
        reply->Success();
        RequestFinish();
        return;
      }
      const auto* index = std::get_if<int32_t>(&value);
      if (index && *index >= 0 && static_cast<size_t>(*index) < entry_count_) {
        reply->Success();
        RequestFinish(*index);
        return;
      }
      reply->Error("bad_args");
      return;
    }
    reply->Success();
  }

  HWND window_ = nullptr;
  HWND child_ = nullptr;
  WPARAM generation_ = 0;
  size_t entry_count_ = 0;
  int activation_checks_left_ = 0;
  bool ready_ = false;
  bool session_sent_ = false;
  bool visible_ = false;
  bool closing_ = false;
  std::optional<int> selected_;
  const char* error_ = nullptr;
  std::optional<Value> data_;
  std::unique_ptr<Result> result_;
  std::unique_ptr<flutter::FlutterViewController> controller_;
  std::unique_ptr<flutter::MethodChannel<Value>> channel_;
};

AutoTypeWindow::~AutoTypeWindow() = default;

bool AutoTypeWindow::Initialize(flutter::BinaryMessenger* messenger) {
  if (g_instance != nullptr) return true;
  g_instance = new AutoTypeWindow();
  g_instance->picker_ = std::make_unique<Picker>();

  HINSTANCE instance = GetModuleHandle(nullptr);

  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(WNDCLASSEXW);
  wc.lpfnWndProc = AutoTypeWindow::WndProc;
  wc.hInstance = instance;
  wc.lpszClassName = kClassName;
  RegisterClassExW(&wc);

  wc.lpfnWndProc = Picker::WindowProc;
  wc.lpszClassName = kPickerClassName;
  wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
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
  g_instance->picker_->Shutdown();
  if (g_instance->channel_) g_instance->channel_->SetMethodCallHandler(nullptr);
  if (g_instance->hotkey_id_) UnregisterHotKey(g_instance->hwnd_, g_instance->hotkey_id_);
  if (g_instance->hwnd_) DestroyWindow(g_instance->hwnd_);
  delete g_instance;
  g_instance = nullptr;
}

void AutoTypeWindow::ReportPickerActivity(const MSG& message) {
  if (g_instance) g_instance->picker_->ReportActivity(message);
}

LRESULT CALLBACK AutoTypeWindow::WndProc(HWND hwnd, UINT message,
                                         WPARAM wParam, LPARAM lParam) {
  if (g_instance && message == kPickerWarmupMessage) {
    if (g_instance->hotkey_id_) g_instance->picker_->WarmUp();
    return 0;
  }
  if (g_instance && message == kPickerFrameMessage) {
    g_instance->picker_->ShowFrame(wParam);
    return 0;
  }
  if (g_instance && message == kPickerFinishMessage) {
    g_instance->picker_->FinishRequested(wParam, lParam != 0);
    return 0;
  }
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
    const bool registered = SetHotkey(call.arguments());
    result->Success(flutter::EncodableValue(registered));
    if (registered && hotkey_id_) PostMessageW(hwnd_, kPickerWarmupMessage, 0, 0);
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
    picker_->RequestFinish();
    claimed_ = false;
    target_ = nullptr;
    target_process_ = 0;
    result->Success();
    return;
  }
  if (method == "showPicker") {
    if (!claimed_ || !TargetExists() || picker_->IsOpen()) {
      result->Error("target_unavailable");
      return;
    }
    picker_->Show(target_, call.arguments(), std::move(result));
    return;
  }
  if (method == "cancelPicker") {
    picker_->RequestFinish();
    result->Success();
    return;
  }
  if (method == "restoreTarget") {
    if (claimed_ && TargetExists() && GetForegroundWindow() != target_) {
      SetForegroundWindow(target_);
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

bool AutoTypeWindow::HotkeyReleased() const {
  return !KeyDown(VK_CONTROL) && !KeyDown(VK_MENU) && !KeyDown(VK_SHIFT) &&
         !KeyDown(VK_LWIN) && !KeyDown(VK_RWIN) &&
         (!hotkey_id_ || !KeyDown(hotkey_key_));
}

bool AutoTypeWindow::TargetReady() const {
  return claimed_ && TargetExists() && GetForegroundWindow() == target_ &&
         HotkeyReleased();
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
