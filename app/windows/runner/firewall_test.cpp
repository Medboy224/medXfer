#include "firewall.h"

#include <objbase.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cwchar>
#include <functional>
#include <memory>
#include <thread>
#include <vector>

namespace {

int failures = 0;

void Check(bool cond, const char* name, const char* detail) {
  if (!cond) {
    std::fprintf(stderr, "FAIL %s: %s\n", name, detail);
    ++failures;
  }
}

void PumpMessagesUntil(const std::function<bool()>& stop, int max_ms) {
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(max_ms);
  while (!stop() && std::chrono::steady_clock::now() < deadline) {
    MSG msg{};
    while (::PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      ::TranslateMessage(&msg);
      ::DispatchMessageW(&msg);
    }
    if (!stop()) {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
  }
}

void TestBuildElevationRequestNoShell() {
  const std::wstring weird = L"C:\\Users\\t & e\\%TEMP%\\\"medxfer\"\\medxfer.exe";
  const FirewallElevationRequest req = BuildFirewallElevationRequest(weird);
  Check(req.file == weird, "TestBuildElevationRequestNoShell", "lpFile must be executable path");
  Check(req.parameters == L"--allow-firewall", "TestBuildElevationRequestNoShell",
        "lpParameters must only pass --allow-firewall");
  Check(req.file.find(L"cmd.exe") == std::wstring::npos && req.parameters.find(L"netsh") == std::wstring::npos,
        "TestBuildElevationRequestNoShell", "must not invoke cmd.exe or netsh");
}

void TestIsFirewallAllowCommand() {
  wchar_t exe[] = L"C:\\Program Files\\medXfer\\medxfer.exe";
  wchar_t flag[] = L"--allow-firewall";
  wchar_t other[] = L"--other";
  wchar_t* valid[] = {exe, flag};
  wchar_t* one[] = {exe};
  wchar_t* three[] = {exe, flag, other};
  wchar_t* wrong_flag[] = {exe, other};

  Check(IsFirewallAllowCommand(2, valid), "TestIsFirewallAllowCommand", "exact 2-arg command must match");
  Check(!IsFirewallAllowCommand(0, nullptr), "TestIsFirewallAllowCommand", "argc 0 must fail");
  Check(!IsFirewallAllowCommand(1, one), "TestIsFirewallAllowCommand", "argc 1 must fail");
  Check(!IsFirewallAllowCommand(3, three), "TestIsFirewallAllowCommand", "argc 3 must fail");
  Check(!IsFirewallAllowCommand(2, wrong_flag), "TestIsFirewallAllowCommand", "wrong flag must fail");
}

void TestPlanFirewallCleanup() {
  const std::wstring self = L"C:\\Apps\\medXfer\\medxfer.exe";
  const std::vector<ExistingFirewallRule> rules = {
      // Exclusive inbound rules for self (same name TCP+UDP, mixed case, allow+block): all removed.
      {L"medXfer", L"c:\\apps\\medxfer\\medxfer.exe", true, true, true},
      {L"medXfer", L"C:\\Apps\\medXfer\\medxfer.exe", true, true, false},
      {L"medxfer-udp", L"C:\\Apps\\medXfer\\medxfer.exe", true, false, true},
      // Outbound rule for self: preserved, and its name becomes shared if used inbound too.
      {L"medXfer Outbound", L"C:\\Apps\\medXfer\\medxfer.exe", false, true, true},
      // Other program's rule: preserved.
      {L"Other App", L"C:\\Apps\\Other\\other.exe", true, true, false},
      // Blocking inbound rule for self sharing its name (case-insensitive) with another program's rule.
      {L"SharedRule", L"C:\\Apps\\Other\\other.exe", true, true, true},
      {L"sharedrule", L"C:\\Apps\\medXfer\\medxfer.exe", true, true, false},
      // Disabled blocking inbound rule with shared name: no action needed.
      {L"SharedRule", L"C:\\Apps\\medXfer\\medxfer.exe", true, false, false},
  };

  const FirewallCleanupPlan plan = PlanFirewallCleanup(rules, self);
  Check(plan.remove_names.size() == 3, "TestPlanFirewallCleanup", "expected 3 exclusive inbound removals");
  if (plan.remove_names.size() == 3) {
    Check(plan.remove_names[0] == L"medXfer" && plan.remove_names[1] == L"medXfer" &&
              plan.remove_names[2] == L"medxfer-udp",
          "TestPlanFirewallCleanup", "unexpected remove_names list");
  }
  Check(plan.disable_indices.size() == 1 && plan.disable_indices[0] == 6, "TestPlanFirewallCleanup",
        "expected shared blocking rule at index 6 to be disabled");
}

void TestFirewallAllowAsyncOffUiThread() {
  const DWORD ui_tid = ::GetCurrentThreadId();
  auto alive = std::make_shared<std::atomic<bool>>(true);
  std::atomic<bool> done_called{false};
  std::atomic<DWORD> worker_tid{0};
  std::atomic<DWORD> callback_tid{0};
  bool callback_result = false;

  const auto start = std::chrono::steady_clock::now();
  FirewallAllowWithRunner(
      alive,
      [&worker_tid]() -> bool {
        worker_tid.store(::GetCurrentThreadId());
        std::this_thread::sleep_for(std::chrono::milliseconds(150));
        return true;
      },
      [&](bool allowed) {
        callback_tid.store(::GetCurrentThreadId());
        callback_result = allowed;
        done_called.store(true);
      });
  const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now() - start);
  Check(elapsed.count() < 50, "TestFirewallAllowAsyncOffUiThread", "must return immediately on UI thread");

  PumpMessagesUntil([&done_called]() { return done_called.load(); }, 3000);
  Check(done_called.load(), "TestFirewallAllowAsyncOffUiThread", "callback did not arrive in time");
  Check(worker_tid.load() != 0 && worker_tid.load() != ui_tid, "TestFirewallAllowAsyncOffUiThread",
        "runner must execute off UI thread");
  Check(callback_tid.load() == ui_tid, "TestFirewallAllowAsyncOffUiThread",
        "callback must execute on UI thread");
  Check(callback_result, "TestFirewallAllowAsyncOffUiThread", "expected true result");
}

void TestFirewallAllowAsyncPropagatesFalse() {
  const DWORD ui_tid = ::GetCurrentThreadId();
  auto alive = std::make_shared<std::atomic<bool>>(true);
  std::atomic<bool> done_called{false};
  std::atomic<DWORD> callback_tid{0};
  bool callback_result = true;

  FirewallAllowWithRunner(
      alive, []() -> bool { return false; },
      [&](bool allowed) {
        callback_tid.store(::GetCurrentThreadId());
        callback_result = allowed;
        done_called.store(true);
      });

  PumpMessagesUntil([&done_called]() { return done_called.load(); }, 2000);
  Check(done_called.load(), "TestFirewallAllowAsyncPropagatesFalse", "callback did not arrive");
  Check(callback_tid.load() == ui_tid, "TestFirewallAllowAsyncPropagatesFalse", "expected UI thread");
  Check(!callback_result, "TestFirewallAllowAsyncPropagatesFalse", "expected false result");
}

void TestFirewallAllowAsyncAbortsWhenNotAlive() {
  auto alive = std::make_shared<std::atomic<bool>>(true);
  std::atomic<bool> worker_started{false};
  std::atomic<bool> done_called{false};

  FirewallAllowWithRunner(
      alive,
      [&worker_started]() -> bool {
        worker_started.store(true);
        std::this_thread::sleep_for(std::chrono::milliseconds(80));
        return true;
      },
      [&done_called](bool) { done_called.store(true); });

  while (!worker_started.load()) {
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  alive->store(false);
  PumpMessagesUntil([&done_called]() { return done_called.load(); }, 250);
  Check(!done_called.load(), "TestFirewallAllowAsyncAbortsWhenNotAlive",
        "callback must not run after alive becomes false");
}

}  // namespace

int main() {
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  TestBuildElevationRequestNoShell();
  TestIsFirewallAllowCommand();
  TestPlanFirewallCleanup();
  TestFirewallAllowAsyncOffUiThread();
  TestFirewallAllowAsyncPropagatesFalse();
  TestFirewallAllowAsyncAbortsWhenNotAlive();
  ::CoUninitialize();
  if (failures != 0) {
    std::fprintf(stderr, "%d test(s) failed\n", failures);
    return 1;
  }
  std::printf("PASS: all 6 firewall C++ tests passed\n");
  return 0;
}
