#ifndef RUNNER_AUTOTYPE_WINDOW_H_
#define RUNNER_AUTOTYPE_WINDOW_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <memory>

// Owns the global AutoType hotkey and native text typing. A hidden window is
// created to receive WM_HOTKEY messages; keystrokes are injected with
// SendInput and reported back to Dart over the "keestone/autotype" channel.
class AutoTypeWindow {
 public:
  static bool Initialize(flutter::BinaryMessenger* messenger);
  static void Shutdown();
  static void ReportPickerActivity(const MSG& message);

  AutoTypeWindow(const AutoTypeWindow&) = delete;
  AutoTypeWindow& operator=(const AutoTypeWindow&) = delete;

 private:
  AutoTypeWindow() = default;
  ~AutoTypeWindow();

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wParam,
                                  LPARAM lParam);

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool TargetExists() const;
  bool HotkeyReleased() const;
  bool TargetReady() const;
  bool TypeText(const std::string& text);
  bool SetHotkey(const flutter::EncodableValue* arguments);

  class Picker;
  std::unique_ptr<Picker> picker_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND hwnd_ = nullptr;
  int hotkey_id_ = 0;
  UINT hotkey_key_ = 0;
  UINT hotkey_modifiers_ = 0;
  int64_t request_id_ = 0;
  HWND target_ = nullptr;
  DWORD target_process_ = 0;
  bool claimed_ = false;
};

#endif  // RUNNER_AUTOTYPE_WINDOW_H_
