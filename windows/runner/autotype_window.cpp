#include "autotype_window.h"

#include <windows.h>
#include <commctrl.h>
#include <windowsx.h>

#include <flutter/encodable_value.h>
#include <flutter/binary_messenger.h>

#include <algorithm>
#include <optional>
#include <string>
#include <vector>

namespace {

const wchar_t kClassName[] = L"KeeStoneAutoTypeWindow";
const wchar_t kPickerClassName[] = L"KeeStoneAutoTypePicker";
constexpr int kSearch = 101;
constexpr int kEntries = 102;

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

bool ContainsIgnoreCase(const std::wstring& text, const std::wstring& query) {
  if (query.empty()) return true;
  const auto length = static_cast<int>(query.size());
  for (size_t i = 0; i + query.size() <= text.size(); ++i) {
    if (CompareStringOrdinal(text.data() + i, length, query.data(), length,
                             TRUE) == CSTR_EQUAL) {
      return true;
    }
  }
  return false;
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

  bool IsOpen() const { return window_ != nullptr; }

  void Show(HWND target, const Value* arguments, std::unique_ptr<Result> result) {
    const auto* map = arguments ? std::get_if<flutter::EncodableMap>(arguments)
                                : nullptr;
    if (!map) {
      result->Error("bad_args");
      return;
    }
    const auto field = [map](const char* key) -> const Value* {
      const auto item = map->find(Value(key));
      return item == map->end() ? nullptr : &item->second;
    };
    const auto label = [&field](const char* key) {
      const auto* value = field(key);
      const auto* string = value ? std::get_if<std::string>(value) : nullptr;
      return string ? WideString(*string) : std::wstring{};
    };
    const auto* entry_value = field("entries");
    const auto* entries =
        entry_value ? std::get_if<flutter::EncodableList>(entry_value) : nullptr;
    if (!entries) {
      result->Error("bad_args");
      return;
    }
    std::vector<Entry> rows;
    for (const auto& value : *entries) {
      const auto* row = std::get_if<flutter::EncodableList>(&value);
      const auto* title =
          row && row->size() == 2 ? std::get_if<std::string>(&(*row)[0]) : nullptr;
      const auto* username = title ? std::get_if<std::string>(&(*row)[1]) : nullptr;
      if (!title || !username) {
        result->Error("bad_args");
        return;
      }
      rows.push_back({WideString(*title), WideString(*username)});
    }

    MONITORINFO monitor = {};
    monitor.cbSize = sizeof(monitor);
    if (!GetMonitorInfoW(MonitorFromWindow(target, MONITOR_DEFAULTTONEAREST),
                         &monitor)) {
      result->Error("target_unavailable");
      return;
    }
    constexpr DWORD style = WS_POPUP | WS_CAPTION | WS_SYSMENU;
    constexpr DWORD ex_style = WS_EX_TOOLWINDOW | WS_EX_TOPMOST;
    const auto title = label("title");
    const RECT work = monitor.rcWork;
    window_ = CreateWindowExW(ex_style, kPickerClassName, title.c_str(), style,
                              work.left, work.top, 1, 1, nullptr, nullptr,
                              GetModuleHandle(nullptr), this);
    if (!window_) {
      result->Error("internal_error");
      return;
    }
    result_ = std::move(result);
    entries_ = std::move(rows);
    no_results_ = label("noResults");
    const UINT dpi = GetDpiForWindow(window_);
    const auto scale = [dpi](int value) { return MulDiv(value, dpi, 96); };
    RECT frame{0, 0, scale(460), scale(450)};
    AdjustWindowRectExForDpi(&frame, style, FALSE, ex_style, dpi);
    const int width = std::min(frame.right - frame.left, work.right - work.left);
    const int height = std::min(frame.bottom - frame.top, work.bottom - work.top);
    SetWindowPos(window_, nullptr, work.left + (work.right - work.left - width) / 2,
                 work.top + (work.bottom - work.top - height) / 2, width, height,
                 SWP_NOZORDER | SWP_NOACTIVATE);
    RECT client{};
    GetClientRect(window_, &client);
    const int inset = scale(14);
    const int content_width = client.right - 2 * inset;
    const int button_y = client.bottom - scale(44);
    const auto hotkey = label("hotkey");
    AddControl(0, L"STATIC", hotkey.c_str(), SS_RIGHT, inset, scale(10),
               content_width, scale(20), 0);
    search_ = AddControl(WS_EX_CLIENTEDGE, L"EDIT", L"",
                         WS_TABSTOP | ES_AUTOHSCROLL, inset, scale(34),
                         content_width, scale(28), kSearch);
    const auto hint = label("search");
    SendMessageW(search_, EM_SETCUEBANNER, TRUE,
                 reinterpret_cast<LPARAM>(hint.c_str()));
    list_ = AddControl(WS_EX_CLIENTEDGE, L"LISTBOX", L"",
                       WS_TABSTOP | WS_VSCROLL | LBS_NOINTEGRALHEIGHT |
                           LBS_OWNERDRAWFIXED | LBS_HASSTRINGS,
                       inset, scale(72), content_width,
                       button_y - scale(82), kEntries);
    const auto cancel = label("cancel");
    cancel_ = AddControl(0, L"BUTTON", cancel.c_str(), WS_TABSTOP | BS_PUSHBUTTON,
                         client.right - inset - scale(104), button_y,
                         scale(104), scale(29), IDCANCEL);
    if (!search_ || !list_ || !cancel_) {
      Finish(std::nullopt, "internal_error");
      return;
    }
    row_padding_ = scale(6);
    const HDC dc = GetDC(list_);
    if (dc) {
      const auto old_font = SelectObject(dc, GetStockObject(DEFAULT_GUI_FONT));
      TEXTMETRICW metrics{};
      GetTextMetricsW(dc, &metrics);
      SelectObject(dc, old_font);
      ReleaseDC(list_, dc);
      line_height_ = std::max(scale(16), static_cast<int>(metrics.tmHeight));
    } else {
      line_height_ = scale(16);
    }
    SendMessageW(list_, LB_SETITEMHEIGHT, 0, 2 * (row_padding_ + line_height_));
    Filter();
    ShowWindow(window_, SW_SHOW);
    if (GetForegroundWindow() != window_ && !SetForegroundWindow(window_)) {
      Finish(std::nullopt, "target_unavailable");
      return;
    }
    SetFocus(search_);
  }

  bool HandleMessage(MSG* message) {
    if (!window_ || (message->hwnd != window_ && !IsChild(window_, message->hwnd))) {
      return false;
    }
    switch (message->message) {
      case WM_KEYDOWN:
      case WM_SYSKEYDOWN:
      case WM_LBUTTONDOWN:
      case WM_MBUTTONDOWN:
      case WM_RBUTTONDOWN:
      case WM_XBUTTONDOWN:
      case WM_NCLBUTTONDOWN:
      case WM_MOUSEWHEEL:
      case WM_MOUSEHWHEEL:
        if (g_instance->channel_) {
          g_instance->channel_->InvokeMethod(kMethodPickerActivity, nullptr);
        }
        break;
    }
    if (message->hwnd == list_ &&
        (message->message == WM_LBUTTONDOWN || message->message == WM_LBUTTONUP)) {
      const auto row = RowAt(message->lParam);
      if (message->message == WM_LBUTTONDOWN && row) {
        SetFocus(list_);
        SetCapture(list_);
        clicked_row_ = row;
        SendMessageW(list_, LB_SETCURSEL, *clicked_row_, 0);
        return true;
      }
      if (message->message == WM_LBUTTONUP && clicked_row_) {
        const bool selected = row == clicked_row_;
        clicked_row_.reset();
        if (GetCapture() == list_) {
          ReleaseCapture();
          if (selected) Finish(visible_[*row]);
        }
        return true;
      }
    }
    if (message->message == WM_KEYDOWN || message->message == WM_KEYUP) {
      if (message->wParam == VK_ESCAPE || message->wParam == VK_RETURN) {
        if (message->message == WM_KEYUP) {
          if (message->wParam == VK_ESCAPE || GetFocus() == cancel_) {
            Finish();
          } else {
            Select();
          }
        }
        return true;
      }
      if (message->message == WM_KEYDOWN && message->hwnd == search_ &&
          message->wParam == VK_DOWN && !visible_.empty()) {
        SetFocus(list_);
        return true;
      }
    }
    return IsDialogMessageW(window_, message) != FALSE;
  }

  void Finish(std::optional<int> index = std::nullopt, const char* error = nullptr) {
    if (!window_) return;
    const HWND window = window_;
    window_ = nullptr;
    DestroyWindow(window);
    search_ = list_ = cancel_ = nullptr;
    clicked_row_.reset();
    entries_.clear();
    visible_.clear();
    if (!result_) return;
    auto result = std::move(result_);
    if (error) {
      result->Error(error);
    } else if (index) {
      result->Success(Value(*index));
    } else {
      result->Success();
    }
  }

  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam) {
    if (message == WM_NCCREATE) {
      const auto* create = reinterpret_cast<const CREATESTRUCTW*>(lparam);
      SetWindowLongPtrW(window, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto* picker = reinterpret_cast<Picker*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    if (picker && message == WM_CLOSE) {
      picker->Finish();
      return 0;
    }
    if (picker && message == WM_DRAWITEM && wparam == kEntries) {
      picker->DrawRow(*reinterpret_cast<const DRAWITEMSTRUCT*>(lparam));
      return TRUE;
    }
    if (picker && message == WM_COMMAND) {
      switch (LOWORD(wparam)) {
        case kSearch:
          if (HIWORD(wparam) == EN_CHANGE && picker->list_) picker->Filter();
          return 0;
        case IDCANCEL:
          picker->Finish();
          return 0;
      }
    }
    return DefWindowProcW(window, message, wparam, lparam);
  }

 private:
  struct Entry {
    std::wstring title;
    std::wstring username;
  };

  HWND AddControl(DWORD ex_style, const wchar_t* type, const wchar_t* text,
                  DWORD style, int x, int y, int width, int height, int id) {
    HWND control = CreateWindowExW(
        ex_style, type, text, style | WS_CHILD | WS_VISIBLE, x, y, width, height,
        window_, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
        GetModuleHandle(nullptr), nullptr);
    SendMessageW(control, WM_SETFONT,
                 reinterpret_cast<WPARAM>(GetStockObject(DEFAULT_GUI_FONT)), TRUE);
    return control;
  }

  std::optional<WORD> RowAt(LPARAM coordinates) const {
    const auto item = SendMessageW(list_, LB_ITEMFROMPOINT, 0, coordinates);
    const WORD row = LOWORD(item);
    if (HIWORD(item) != 0 || row >= visible_.size()) return std::nullopt;
    RECT bounds{};
    const POINT point{GET_X_LPARAM(coordinates), GET_Y_LPARAM(coordinates)};
    if (SendMessageW(list_, LB_GETITEMRECT, row,
                     reinterpret_cast<LPARAM>(&bounds)) == LB_ERR ||
        !PtInRect(&bounds, point)) {
      return std::nullopt;
    }
    return row;
  }

  void DrawRow(const DRAWITEMSTRUCT& item) const {
    const bool selected = (item.itemState & ODS_SELECTED) != 0;
    const int background = selected ? COLOR_HIGHLIGHT : COLOR_WINDOW;
    const int foreground = selected ? COLOR_HIGHLIGHTTEXT : COLOR_WINDOWTEXT;
    FillRect(item.hDC, &item.rcItem, GetSysColorBrush(background));
    if (item.itemID == static_cast<UINT>(-1)) return;

    const int saved = SaveDC(item.hDC);
    SetBkMode(item.hDC, TRANSPARENT);
    SetTextColor(item.hDC, GetSysColor(foreground));
    SelectObject(item.hDC, GetStockObject(DEFAULT_GUI_FONT));
    RECT line = item.rcItem;
    line.left += row_padding_;
    line.right -= row_padding_;
    line.top += row_padding_;
    line.bottom = line.top + line_height_;
    constexpr UINT format = DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX;
    if (item.itemID < visible_.size()) {
      const auto& entry = entries_[visible_[item.itemID]];
      DrawTextW(item.hDC, entry.title.c_str(), -1, &line, format);
      line.top += line_height_;
      line.bottom += line_height_;
      DrawTextW(item.hDC, entry.username.c_str(), -1, &line, format);
    } else if (visible_.empty()) {
      DrawTextW(item.hDC, no_results_.c_str(), -1, &line, format);
    }
    if ((item.itemState & ODS_FOCUS) != 0 && item.itemID < visible_.size()) {
      DrawFocusRect(item.hDC, &item.rcItem);
    }
    RestoreDC(item.hDC, saved);
  }

  void Filter() {
    const int count = GetWindowTextLengthW(search_);
    std::wstring query(count + 1, L'\0');
    query.resize(GetWindowTextW(search_, query.data(), count + 1));
    const auto first = query.find_first_not_of(L" \t\r\n");
    query = first == std::wstring::npos
                ? L""
                : query.substr(first, query.find_last_not_of(L" \t\r\n") - first + 1);
    visible_.clear();
    SendMessageW(list_, LB_RESETCONTENT, 0, 0);
    for (size_t i = 0; i < entries_.size(); ++i) {
      const auto& entry = entries_[i];
      if (!ContainsIgnoreCase(entry.title, query) &&
          !ContainsIgnoreCase(entry.username, query)) {
        continue;
      }
      // Keep a textual label for accessibility while drawing each field separately.
      const auto label = entry.username.empty()
                             ? entry.title : entry.title + L"    " + entry.username;
      const auto row = SendMessageW(list_, LB_ADDSTRING, 0,
                                    reinterpret_cast<LPARAM>(label.c_str()));
      if (row >= 0) visible_.push_back(static_cast<int>(i));
    }
    if (visible_.empty()) {
      SendMessageW(list_, LB_ADDSTRING, 0,
                   reinterpret_cast<LPARAM>(no_results_.c_str()));
    } else {
      SendMessageW(list_, LB_SETCURSEL, 0, 0);
    }
    InvalidateRect(list_, nullptr, TRUE);
  }

  void Select() {
    const auto row = SendMessageW(list_, LB_GETCURSEL, 0, 0);
    if (row >= 0 && static_cast<size_t>(row) < visible_.size()) {
      Finish(visible_[row]);
    }
  }

  HWND window_ = nullptr;
  HWND search_ = nullptr;
  HWND list_ = nullptr;
  HWND cancel_ = nullptr;
  std::vector<Entry> entries_;
  std::vector<int> visible_;
  std::optional<WORD> clicked_row_;
  int row_padding_ = 0;
  int line_height_ = 0;
  std::wstring no_results_;
  std::unique_ptr<Result> result_;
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
  wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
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
  g_instance->picker_->Finish();
  if (g_instance->channel_) g_instance->channel_->SetMethodCallHandler(nullptr);
  if (g_instance->hotkey_id_) UnregisterHotKey(g_instance->hwnd_, g_instance->hotkey_id_);
  if (g_instance->hwnd_) DestroyWindow(g_instance->hwnd_);
  delete g_instance;
  g_instance = nullptr;
}

bool AutoTypeWindow::HandlePickerMessage(MSG* message) {
  return g_instance && g_instance->picker_->HandleMessage(message);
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
    picker_->Finish();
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
    picker_->Finish();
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
