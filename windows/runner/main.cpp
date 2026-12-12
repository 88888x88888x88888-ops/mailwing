#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "splash_window.h"
#include "utils.h"

namespace {

bool FocusExistingInstanceIfAlive() {
  HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"MailWing");
  if (!existing) {
    return false;
  }
  DWORD_PTR res = 0;
  if (::SendMessageTimeoutW(existing, WM_NULL, 0, 0, SMTO_ABORTIFHUNG, 1500,
                            &res) == 0) {
    return false;
  }
  ::AllowSetForegroundWindow(ASFW_ANY);
  if (::IsIconic(existing)) {
    ::ShowWindow(existing, SW_RESTORE);
  } else {
    ::ShowWindow(existing, SW_SHOW);
  }
  ::BringWindowToTop(existing);
  ::SetForegroundWindow(existing);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  HANDLE single_mutex =
      ::CreateMutexW(nullptr, FALSE, L"Local\\MailWingSingleInstance");
  if (single_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    if (FocusExistingInstanceIfAlive()) {
      ::CloseHandle(single_mutex);
      return EXIT_SUCCESS;
    }
  }

  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  SplashWindow::LogStartupEvent("wWinMain_start");
  SplashWindow splash;
  splash.Show(instance);

  flutter::DartProject project(L"data");
  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  window.SetOnWindowShownCallback([&splash]() { splash.Close(); });
  Win32Window::Point origin(48, 32);
  Win32Window::Size size(1360, 840);
  if (!window.Create(L"MailWing", origin, size)) {
    splash.Close();
    if (single_mutex != nullptr) {
      ::CloseHandle(single_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_mutex != nullptr) {
    ::CloseHandle(single_mutex);
  }
  return EXIT_SUCCESS;
}
