#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  const auto has_argument = [&](const char* value) {
    return std::find(command_line_arguments.begin(), command_line_arguments.end(), value) !=
           command_line_arguments.end();
  };
  const bool self_test = has_argument("--self-test");
  const bool startup = has_argument("--startup");
  const bool isolated = self_test || has_argument("--demo");
  HANDLE single_instance = ::CreateMutexW(
      nullptr, FALSE, isolated ? L"Local\\CineVaultServerConsoleTest" : L"Local\\CineVaultServerConsole");
  if (!single_instance) {
    return EXIT_FAILURE;
  }
  if (::GetLastError() == ERROR_ALREADY_EXISTS) {
    if (!startup && !isolated) {
      // Le titre suit la langue de Régie (français ou anglais).
      HWND existing = ::FindWindowW(nullptr, L"CinéVault · Serveur");
      if (!existing) existing = ::FindWindowW(nullptr, L"CinéVault · Server");
      if (existing) {
        ::ShowWindow(existing, ::IsIconic(existing) ? SW_RESTORE : SW_SHOW);
        ::SetForegroundWindow(existing);
      }
    }
    ::CloseHandle(single_instance);
    return EXIT_SUCCESS;
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  const HRESULT com_status = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  int exit_code = EXIT_FAILURE;
  {
    FlutterWindow window(project, false);
    Win32Window::Point origin(10, 10);
    Win32Window::Size size(1440, 940);
    if (window.Create(L"CinéVault · Serveur", origin, size)) {
      window.SetQuitOnClose(true);

      ::MSG msg{};
      BOOL status;
      while ((status = ::GetMessage(&msg, nullptr, 0, 0)) > 0) {
        ::TranslateMessage(&msg);
        ::DispatchMessage(&msg);
      }
      if (status == 0) {
        exit_code = static_cast<int>(msg.wParam);
      }
    }
  }

  if (SUCCEEDED(com_status)) {
    ::CoUninitialize();
  }
  ::CloseHandle(single_instance);
  return exit_code;
}
