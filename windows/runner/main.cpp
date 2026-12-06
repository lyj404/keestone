#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cstdlib>
#include <memory>

#include "autotype_window.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kActivationEventName[] =
    L"Local\\com.keestone.keestone.Activate";

void ActivateWindow(HWND window) {
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  } else if (!::IsWindowVisible(window)) {
    ::ShowWindow(window, SW_SHOW);
  }
  if (!::SetForegroundWindow(window)) {
    FLASHWINFO flash = {sizeof(flash), window, FLASHW_TRAY, 3, 0};
    ::FlashWindowEx(&flash);
  }
}

int RunMessageLoop(FlutterWindow& window, HANDLE activation_event) {
  for (;;) {
    // Keep activation requests queued even if they arrive before the window
    // is created, and handle them on the same thread as the window messages.
    switch (::MsgWaitForMultipleObjectsEx(1, &activation_event, INFINITE,
                                          QS_ALLINPUT, MWMO_INPUTAVAILABLE)) {
      case WAIT_OBJECT_0:
        if (HWND handle = window.GetHandle()) {
          ActivateWindow(handle);
        }
        break;
      case WAIT_OBJECT_0 + 1: {
        MSG msg;
        if (::PeekMessage(&msg, nullptr, 0, 0, PM_REMOVE)) {
          if (msg.message == WM_QUIT) {
            return static_cast<int>(msg.wParam);
          }
          AutoTypeWindow::ReportPickerActivity(msg);
          ::TranslateMessage(&msg);
          ::DispatchMessage(&msg);
        }
        break;
      }
      default:
        return EXIT_FAILURE;
    }
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  HANDLE event = ::CreateEventW(nullptr, FALSE, FALSE, kActivationEventName);
  const DWORD event_status = ::GetLastError();
  if (event == nullptr) {
    return EXIT_FAILURE;
  }
  const std::unique_ptr<void, decltype(&::CloseHandle)> activation_event(
      event, ::CloseHandle);
  if (event_status == ERROR_ALREADY_EXISTS) {
    // A launcher started from Explorer can pass its foreground permission to
    // the running process. If it's still starting, the event stays signaled.
    if (HWND window = Win32Window::FindExistingWindow()) {
      DWORD process_id = 0;
      if (::GetWindowThreadProcessId(window, &process_id) != 0) {
        ::AllowSetForegroundWindow(process_id);
      }
    }
    return ::SetEvent(event) ? EXIT_SUCCESS : EXIT_FAILURE;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(940, 720);
  int result = EXIT_FAILURE;
  if (window.Create(L"keestone", origin, size)) {
    window.SetQuitOnClose(true);
    result = RunMessageLoop(window, event);
  }

  window.Destroy();
  ::CoUninitialize();
  return result;
}
