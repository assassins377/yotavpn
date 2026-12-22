#include "flutter_window.h"

#include <commdlg.h>
#include <tlhelp32.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"
#include "desktop_controls.h"

namespace {

std::optional<flutter::EncodableList> RunningExecutables() {
  DWORD current_session = 0;
  if (!ProcessIdToSessionId(GetCurrentProcessId(), &current_session)) {
    return std::nullopt;
  }

  const HANDLE raw_snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (raw_snapshot == INVALID_HANDLE_VALUE) {
    return std::nullopt;
  }
  using ScopedHandle = std::unique_ptr<void, decltype(&CloseHandle)>;
  const ScopedHandle snapshot(raw_snapshot, CloseHandle);
  PROCESSENTRY32W entry = {};
  entry.dwSize = sizeof(entry);
  if (!Process32FirstW(snapshot.get(), &entry)) {
    if (GetLastError() == ERROR_NO_MORE_FILES) {
      return flutter::EncodableList{};
    }
    return std::nullopt;
  }

  flutter::EncodableList executables;
  std::vector<wchar_t> path(32768);
  do {
    DWORD session = 0;
    if (!ProcessIdToSessionId(entry.th32ProcessID, &session) ||
        session != current_session) {
      continue;
    }
    const ScopedHandle process(
        OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ProcessID),
        CloseHandle);
    DWORD length = static_cast<DWORD>(path.size());
    if (process && QueryFullProcessImageNameW(process.get(), 0, path.data(),
                                             &length) &&
        length < path.size()) {
      path[length] = L'\0';
      executables.emplace_back(Utf8FromUtf16(path.data()));
    }
  } while (Process32NextW(snapshot.get(), &entry));

  if (GetLastError() != ERROR_NO_MORE_FILES) {
    return std::nullopt;
  }
  return executables;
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
  tray_ready_ = desktop::Icon(GetHandle(), NIM_ADD);
  RegisterPlugins(flutter_controller_->engine());
  flutter::MethodChannel<flutter::EncodableValue> platform_channel(
      flutter_controller_->engine()->messenger(), "io.yotavpn/windows",
      &flutter::StandardMethodCodec::GetInstance());
  platform_channel.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "guardStart") {
      const auto* arg = call.arguments();
      const auto* address = arg ? std::get_if<std::string>(arg) : nullptr;
      result->Success(flutter::EncodableValue(address && guard_.Start(GetHandle(), *address)));
      return;
    }
    if (call.method_name() == "guardRead" || call.method_name() == "guardStop") {
      result->Success(flutter::EncodableValue(guard_.Status(call.method_name() == "guardStop")));
      return;
    }
    if (call.method_name() == "startupRead" || call.method_name() == "startupOn" ||
        call.method_name() == "startupOff") {
      bool enabled = false;
      if (desktop::Startup(call.method_name(), &enabled)) {
        result->Success(flutter::EncodableValue(enabled));
      } else {
        result->Error("startup", "Cannot access this copy's startup entry.");
      }
      return;
    }
    if (call.method_name() == "listRunningExecutables") {
      auto executables = RunningExecutables();
      if (executables) {
        result->Success(flutter::EncodableValue(std::move(*executables)));
      } else {
        result->Error("process_list", "Could not read running applications.");
      }
      return;
    }
    if (call.method_name() != "pickExecutable") {
      result->NotImplemented();
      return;
    }

    std::vector<wchar_t> path(32768);
    OPENFILENAMEW dialog = {};
    dialog.lStructSize = sizeof(dialog);
    dialog.hwndOwner = GetHandle();
    dialog.lpstrFilter = L"Executable files (*.exe)\0*.exe\0";
    dialog.lpstrFile = path.data();
    dialog.nMaxFile = static_cast<DWORD>(path.size());
    dialog.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR |
                   OFN_HIDEREADONLY | OFN_EXPLORER;
    if (GetOpenFileNameW(&dialog)) {
      result->Success(flutter::EncodableValue(Utf8FromUtf16(path.data())));
    } else if (CommDlgExtendedError() != 0) {
      result->Error("file_dialog", "Could not open the executable picker.");
    } else {
      result->Success();
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  guard_.Close();
  if (tray_ready_) desktop::Icon(GetHandle(), NIM_DELETE);
  tray_ready_ = false;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  static const UINT explorer = RegisterWindowMessageW(L"TaskbarCreated");
  if (explorer && message == explorer) {
    tray_ready_ = desktop::Icon(hwnd, NIM_ADD);
    if (!tray_ready_) desktop::Restore(hwnd);
  }
  if (message == desktop::trayMessage) {
    if (desktop::Tray(hwnd, lparam) && flutter_controller_) {
      flutter::MethodChannel<flutter::EncodableValue> tray(
          flutter_controller_->engine()->messenger(), "io.yotavpn/tray",
          &flutter::StandardMethodCodec::GetInstance());
      tray.InvokeMethod("pickProfile", nullptr);
    }
    return 0;
  }
  if (message == WM_SYSCOMMAND && (wparam & 0xfff0) == SC_MINIMIZE &&
      tray_ready_ && desktop::Icon(hwnd, NIM_MODIFY)) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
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
