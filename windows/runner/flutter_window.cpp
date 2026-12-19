#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <shlobj.h>

#include <filesystem>
#include <optional>
#include <variant>

#include "autotype_window.h"
#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

namespace {

std::string PrepareBrowserEndpoint() {
  PWSTR app_data = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &app_data))) {
    return {};
  }
  const auto directory = std::filesystem::path(app_data) / L"KeeStoneBrowser";
  CoTaskMemFree(app_data);
  if (!CreateDirectoryW(directory.c_str(), nullptr) &&
      GetLastError() != ERROR_ALREADY_EXISTS) {
    return {};
  }
  const DWORD attributes = GetFileAttributesW(directory.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      !(attributes & FILE_ATTRIBUTE_DIRECTORY) ||
      (attributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
    return {};
  }
  return Utf8FromUtf16((directory / L"endpoint-v1").c_str());
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  window_theme_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "keestone/window_theme",
          &flutter::StandardMethodCodec::GetInstance());
  window_theme_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name().compare("setTitleBarDark") == 0) {
          const flutter::EncodableValue* args = call.arguments();
          const bool* dark =
              args != nullptr ? std::get_if<bool>(args) : nullptr;
          if (dark == nullptr) {
            result->Error("bad_args", "Expected a bool argument.");
            return;
          }
          SetTitleBarDark(*dark);
          HWND hwnd = GetHandle();
          BOOL readback = FALSE;
          if (hwnd != nullptr) {
            DwmGetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE,
                                  &readback, sizeof(readback));
          }
          flutter::EncodableMap reply;
          reply[flutter::EncodableValue("hwnd")] = flutter::EncodableValue(
              static_cast<int64_t>(reinterpret_cast<uintptr_t>(hwnd)));
          reply[flutter::EncodableValue("readback")] =
              flutter::EncodableValue(readback == TRUE);
          result->Success(flutter::EncodableValue(reply));
          return;
        }
        result->NotImplemented();
      });

  window_lifecycle_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "keestone/window_lifecycle",
          &flutter::StandardMethodCodec::GetInstance());
  window_lifecycle_channel_->SetMethodCallHandler(
      [](const auto& call, auto result) {
        if (call.method_name() != "quit") {
          result->NotImplemented();
          return;
        }
        result->Success();
        // Let the runner destroy the engine after the platform callback returns.
        // nativeapi 0.5 can destroy it inside an FFI close-event callback.
        ::PostQuitMessage(0);
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  // AutoType registers the saved shortcut through this method channel.
  AutoTypeWindow::Initialize(flutter_controller_->engine()->messenger());
  browser_integration_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "keestone/browser_integration",
          &flutter::StandardMethodCodec::GetInstance());
  browser_integration_channel_->SetMethodCallHandler(
      [](const auto& call, auto result) {
        if (call.method_name() != "prepareEndpoint") {
          result->NotImplemented();
          return;
        }
        const auto path = PrepareBrowserEndpoint();
        if (path.empty()) {
          result->Error("endpoint_unavailable");
          return;
        }
        result->Success(flutter::EncodableValue(path));
      });

  return true;
}

void FlutterWindow::OnDestroy() {
  AutoTypeWindow::Shutdown();
  browser_integration_channel_.reset();
  window_lifecycle_channel_.reset();
  window_theme_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
