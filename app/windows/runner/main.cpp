#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <windows.h>

#include "com_guard.h"
#include "firewall.h"
#include "flutter_window.h"
#include "single_instance.h"
#include "utils.h"

namespace {

class ScopedHandle {
 public:
  explicit ScopedHandle(HANDLE h) : h_(h) {}
  ~ScopedHandle() {
    if (h_ != nullptr) ::CloseHandle(h_);
  }
  ScopedHandle(const ScopedHandle&) = delete;
  ScopedHandle& operator=(const ScopedHandle&) = delete;

 private:
  HANDLE h_;
};

// Finds the already-running medXfer window and forwards CLI paths via WM_COPYDATA (#490).
void ForwardToExistingInstance(const std::vector<std::string>& args) {
  HWND existing = nullptr;
  for (int attempt = 0; attempt < 20; ++attempt) {
    existing = ::FindWindowW(kMainWindowClassName, kMainWindowTitle);
    if (existing != nullptr) break;
    ::Sleep(100);
  }
  if (existing == nullptr) return;

  DWORD pid = 0;
  ::GetWindowThreadProcessId(existing, &pid);
  if (pid != 0) ::AllowSetForegroundWindow(pid);

  std::vector<char> payload = EncodeSharedPathsPayload(args);
  COPYDATASTRUCT cds{};
  cds.dwData = static_cast<ULONG_PTR>(kCopyDataSharePathsMagic);
  cds.cbData = static_cast<DWORD>(payload.size());
  cds.lpData = payload.empty() ? nullptr : payload.data();
  DWORD_PTR result = 0;
  ::SendMessageTimeoutW(existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds),
                        SMTO_ABORTIFHUNG, 5000, &result);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  const bool apply_firewall = IsFirewallAllowCommand(argc, argv);
  if (argv) ::LocalFree(argv);
  if (apply_firewall) {
    ScopedComApartment com;
    const bool ok = com.ok() && FirewallApplyAllow();
    return ok ? EXIT_SUCCESS : EXIT_FAILURE;
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Keep a single medXfer instance per desktop session so right-click "Send to -> medXfer"
  // delivers files into the open window instead of colliding on the core TCP port (#490).
  HANDLE instance_mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutexName);
  const bool already_running =
      instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS;
  ScopedHandle mutex_guard(instance_mutex);
  if (already_running) {
    ForwardToExistingInstance(command_line_arguments);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM before window/controller creation so destructors run before CoUninitialize (#379, H-20).
  ScopedComApartment com;

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(960, 640);  // fits a 1080p screen at 150 %
  if (!window.Create(L"medXfer", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  return EXIT_SUCCESS;
}
