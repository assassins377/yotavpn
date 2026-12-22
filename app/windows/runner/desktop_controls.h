#pragma once
#include <windows.h>
#include <shellapi.h>
#include <string>
#include "resource.h"

namespace desktop {
constexpr UINT trayMessage = WM_APP + 53;
inline bool Icon(HWND hwnd, DWORD command) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd;
  data.uID = 53;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  data.uCallbackMessage = trayMessage;
  data.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(data.szTip, L"YotaVPN");
  return Shell_NotifyIconW(command, &data) != FALSE;
}

inline void Restore(HWND hwnd) {
  ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}

inline bool Tray(HWND hwnd, LPARAM event) {
  if (event == WM_LBUTTONUP) Restore(hwnd);
  if (event != WM_RBUTTONUP) return false;
  POINT mouse{};
  GetCursorPos(&mouse);
  auto menu = CreatePopupMenu();
  AppendMenuW(menu, MF_STRING, 1, L"YotaVPN");
  AppendMenuW(menu, MF_STRING, 3, L"\u0412\u044b\u0431\u0440\u0430\u0442\u044c \u0441\u0435\u0440\u0432\u0435\u0440\u2026");
  AppendMenuW(menu, MF_STRING, 2, L"\u0412\u044b\u0445\u043e\u0434");
  SetForegroundWindow(hwnd);
  const auto item = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                    mouse.x, mouse.y, 0, hwnd, nullptr);
  DestroyMenu(menu);
  if (item == 1 || item == 3) Restore(hwnd);
  if (item == 2) PostMessageW(hwnd, WM_CLOSE, 0, 0);
  return item == 3;
}

inline bool Startup(const std::string& action, bool* enabled) {
  constexpr auto key = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
  constexpr auto name = L"YotaVPN";
  wchar_t path[32768]{};
  const auto size = GetModuleFileNameW(nullptr, path, 32768);
  if (!size || size >= 32768) return false;
  const std::wstring cmd = std::wstring(L"\"") + path + L"\"";
  wchar_t value[32768]{};
  DWORD bytes = sizeof(value);
  auto status = RegGetValueW(HKEY_CURRENT_USER, key, name, RRF_RT_REG_SZ,
                             nullptr, value, &bytes);
  if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND) return false;
  if (status == ERROR_SUCCESS && cmd != value) return false;
  *enabled = status == ERROR_SUCCESS;
  if (action == "startupRead") return true;
  if (action == "startupOn") {
    if (cmd.size() > 260) return false;
    status = RegSetKeyValueW(HKEY_CURRENT_USER, key, name, REG_SZ, cmd.c_str(),
                             static_cast<DWORD>((cmd.size()+1)*sizeof(wchar_t)));
    *enabled = true;
  } else {
    if (!*enabled) return true;
    status = RegDeleteKeyValueW(HKEY_CURRENT_USER, key, name);
    *enabled = false;
  }
  return status == ERROR_SUCCESS;
}
}  // namespace desktop
