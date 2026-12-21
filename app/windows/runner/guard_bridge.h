#pragma once
#include <windows.h>
#include <shellapi.h>
#include <objbase.h>
#include <string>

class GuardBridge {
 public:
  ~GuardBridge() { Close(); }
  void Close() {
    if (stop_) SetEvent(stop_);
    if (stop_) CloseHandle(stop_);
    if (ready_) CloseHandle(ready_);
    if (process_) CloseHandle(process_);
    process_ = ready_ = stop_ = nullptr;
  }
  int Status(bool stop = false) {
    if (!process_) return 0;
    if (WaitForSingleObject(process_, 0) != WAIT_TIMEOUT) {
      Close();
      return 0;
    }
    if (stop) SetEvent(stop_);
    if (WaitForSingleObject(stop_, 0) == WAIT_OBJECT_0) return 3;
    return WaitForSingleObject(ready_, 0) == WAIT_OBJECT_0 ? 2 : 1;
  }
  bool Start(HWND window, const std::string& endpoint) {
    if (Status() || endpoint.empty() || endpoint.size() > 21 ||
        endpoint.find_first_not_of("0123456789. ") != std::string::npos) return false;
    wchar_t file[32768]{};
    auto size = GetModuleFileNameW(nullptr, file, 32768);
    if (!size || size >= 32768) return false;
    std::wstring path(file);
    path.resize(path.find_last_of(L'\\') + 1);
    path += L"yota-guard.exe";
    GUID guid{};
    wchar_t id[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, id, 40)) return false;
    const auto key = std::wstring(L"Local\\YotaGuard-") + id;
    ready_ = CreateEventW(nullptr, TRUE, FALSE, (key + L"-ready").c_str());
    stop_ = CreateEventW(nullptr, TRUE, FALSE, (key + L"-stop").c_str());
    if (!ready_ || !stop_) { Close(); return false; }
    const auto args = std::wstring(endpoint.begin(), endpoint.end()) + L" --ui " +
                      std::to_wstring(GetCurrentProcessId()) + L" " + id;
    SHELLEXECUTEINFOW call{};
    call.cbSize = sizeof(call);
    call.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
    call.hwnd = window;
    call.lpVerb = L"runas";
    call.lpFile = path.c_str();
    call.lpParameters = args.c_str();
    call.nShow = SW_HIDE;
    if (!ShellExecuteExW(&call) || !call.hProcess) { Close(); return false; }
    process_ = call.hProcess;
    return true;
  }
 private:
  HANDLE process_ = nullptr;
  HANDLE ready_ = nullptr;
  HANDLE stop_ = nullptr;
};
