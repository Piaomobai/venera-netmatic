#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <io.h>
#include <windows.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (::AttachConsole(ATTACH_PARENT_PROCESS)) {
    FILE* unused = nullptr;
    if (_fileno(stdout) < 0 || _get_osfhandle(_fileno(stdout)) < 0) {
      freopen_s(&unused, "CONOUT$", "w", stdout);
    }
    if (_fileno(stderr) < 0 || _get_osfhandle(_fileno(stderr)) < 0) {
      freopen_s(&unused, "CONOUT$", "w", stderr);
    }
    FlutterDesktopResyncOutputStreams();
  } else if (::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  const bool is_headless =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--headless") != command_line_arguments.end();
  if (is_headless) {
    char* value = nullptr;
    size_t length = 0;
    _dupenv_s(&value, &length, "FLUTTER_ENGINE_SWITCHES");
    const int count = value ? std::atoi(value) : 0;
    std::free(value);
    if (count >= 0 && count < 50) {
      _putenv_s("FLUTTER_ENGINE_SWITCHES", std::to_string(count + 1).c_str());
      _putenv_s(("FLUTTER_ENGINE_SWITCH_" + std::to_string(count + 1)).c_str(),
                "disable-vm-service");
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  if (is_headless) {
    window.SetAllowMultipleInstances(true);
  }
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Venera Netmatic", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
