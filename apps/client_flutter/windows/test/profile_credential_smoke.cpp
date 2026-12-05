#include "profile_credential.h"

#include <windows.h>
#include <objbase.h>
#include <string>

namespace {
using profile_credential::Secret;
const Secret first{"44f65abc-7b2b-4481-a2b0-b3f0988b1751", "test credential A"};
const Secret second{"226463ef-a2e1-4a04-b89c-b80f9f748327", "test credential B"};
constexpr DWORD saved = 31, denied = 32;

struct Child {
  HANDLE process = nullptr;
  ~Child() {
    if (!process) return;
    if (WaitForSingleObject(process, 0) == WAIT_TIMEOUT) {
      TerminateProcess(process, 3);
      WaitForSingleObject(process, 5000);
    }
    CloseHandle(process);
  }

  bool Start(const std::wstring& target, const std::wstring& event, wchar_t choice) {
    wchar_t exe[MAX_PATH];
    const DWORD n = GetModuleFileNameW(nullptr, exe, MAX_PATH);
    if (!n || n >= MAX_PATH) return false;
    std::wstring command = L"\"" + std::wstring(exe, n) + L"\" --enroll " + target + L" " + event + L" " + choice;
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION child{};
    if (!CreateProcessW(exe, command.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr,
                        &startup, &child)) return false;
    CloseHandle(child.hThread);
    process = child.hProcess;
    return true;
  }

  bool Result(DWORD& code) {
    return WaitForSingleObject(process, 30000) == WAIT_OBJECT_0 && GetExitCodeProcess(process, &code);
  }
};

bool Race(const std::wstring& target, const std::wstring& event, wchar_t other,
          DWORD& left, DWORD& right) {
  HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, event.c_str());
  if (!ready) return false;
  Child a, b;
  const bool ok = a.Start(target, event, L'A') && b.Start(target, event, other) &&
                  SetEvent(ready) && a.Result(left) && b.Result(right);
  CloseHandle(ready);
  return ok;
}

bool Matches(const std::wstring& target, const Secret& expected) {
  const auto item = profile_credential::Read(target);
  return item && item->device == expected.device && item->passphrase == expected.passphrase;
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  using namespace profile_credential;
  if (argc > 1) {
    if (argc != 5 || std::wstring(argv[1]) != L"--enroll" ||
        std::wstring(argv[2]).find(L"SecureMesh/Test/") != 0) return 1;
    HANDLE event = OpenEventW(SYNCHRONIZE, FALSE, argv[3]);
    if (!event) return 2;
    const DWORD wait = WaitForSingleObject(event, 10000);
    CloseHandle(event);
    if (wait != WAIT_OBJECT_0) return 3;
    const bool success = Save(argv[2], std::wstring(argv[4]) == L"A" ? first : second);
    // Simulate process loss immediately after CredWrite, before the UI observes success.
    if (success) TerminateProcess(GetCurrentProcess(), saved);
    return success ? 4 : static_cast<int>(denied);
  }

  GUID guid;
  wchar_t tag[39];
  if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, tag, 39)) return 1;
  const std::wstring base = std::wstring(L"SecureMesh/Test/") + tag;
  const std::wstring event = std::wstring(L"Local\\SecureMesh.CredentialTest.") + tag;
  const std::wstring a = base + L"/A", b = base + L"/B";
  struct Cleanup {
    const std::wstring& a;
    const std::wstring& b;
    ~Cleanup() { Forget(a); Forget(b); }
  } cleanup{a, b};
  DWORD left = 0, right = 0;
  if (GetStatus(a) != Status::available || !Race(a, event, L'A', left, right) ||
      left != saved || right != saved || !Save(a, first) || !Matches(a, first)) return 5;
  if (Save(a, {second.device, first.passphrase}) || Save(a, {first.device, second.passphrase}) ||
      !Matches(a, first)) return 6;
  if (!Race(b, event, L'B', left, right) ||
      !((left == saved && right == denied) || (left == denied && right == saved))) return 7;
  if (!Forget(a) || Read(a) || GetStatus(a) != Status::available) return 8;
  return Matches(b, left == saved ? first : second) ? 0 : 9;
}
