#ifndef RUNNER_FIREWALL_H_
#define RUNNER_FIREWALL_H_

#include <atomic>
#include <cstddef>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include <windows.h>
#include <winrt/Windows.Foundation.h>

// A network this computer is connected to, and whether Windows' firewall lets this program's
// incoming connections in on it (lib/platform/firewall.dart). Real test of 1 November: a PC let
// medXfer in on its cable only, the « Public » profile, and its Wi-Fi was « Private »: the other
// PC could neither connect to it nor receive from it, and nothing said why.
struct FirewallNetwork {
  std::string name;      // as Windows shows it, UTF-8
  std::string category;  // "public", "private" or "domain"
  bool allowed = true;
};

struct FirewallElevationRequest {
  std::wstring file;
  std::wstring parameters;
};

struct ExistingFirewallRule {
  std::wstring name;
  std::wstring app_path;
  bool inbound = false;
  bool enabled = false;
  bool allow = false;
};

struct FirewallCleanupPlan {
  std::vector<std::wstring> remove_names;
  std::vector<size_t> disable_indices;
};

// The networks this computer is on, each with whether the firewall lets this program in, for
// TCP (its connections) and UDP (its discovery). Read without administrator rights.
std::vector<FirewallNetwork> FirewallStatus();

// Builds a direct self-elevation request without cmd.exe or netsh (#376).
FirewallElevationRequest BuildFirewallElevationRequest(const std::wstring& self_path);

// True only when invoked solely with "--allow-firewall" for elevated rule updates (#376).
bool IsFirewallAllowCommand(int argc, wchar_t* const* argv);

// Plans removal of exclusive inbound rules for self_path and disables shared-name blocking rules.
FirewallCleanupPlan PlanFirewallCleanup(const std::vector<ExistingFirewallRule>& rules,
                                        const std::wstring& self_path);

// Applies the inbound allow rule directly via INetFwPolicy2 in the elevated child process (#376).
bool FirewallApplyAllow();

// Runs runner on a background thread and invokes done on the calling UI thread if alive (#325).
winrt::fire_and_forget FirewallAllowWithRunner(std::shared_ptr<std::atomic<bool>> alive,
                                               std::function<bool()> runner,
                                               std::function<void(bool allowed)> done);

// Asks the user (UAC) asynchronously to let this program in on every network profile (#325, #376).
winrt::fire_and_forget FirewallAllowAsync(HWND owner,
                                          std::shared_ptr<std::atomic<bool>> alive,
                                          std::function<void(bool allowed)> done);

#endif  // RUNNER_FIREWALL_H_
