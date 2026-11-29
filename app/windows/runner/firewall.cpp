#include "firewall.h"

#include <netfw.h>
#include <netlistmgr.h>
#include <objbase.h>
#include <oleauto.h>
#include <shellapi.h>
#include <wrl/client.h>

#include <cwchar>
#include <thread>
#include <utility>

using Microsoft::WRL::ComPtr;

namespace {

class ScopedBstr {
 public:
  explicit ScopedBstr(const std::wstring& s)
      : value_(::SysAllocStringLen(s.data(), static_cast<UINT>(s.size()))) {}
  ~ScopedBstr() {
    if (value_) ::SysFreeString(value_);
  }
  ScopedBstr(const ScopedBstr&) = delete;
  ScopedBstr& operator=(const ScopedBstr&) = delete;

  BSTR get() const { return value_; }
  explicit operator bool() const { return value_ != nullptr; }

 private:
  BSTR value_ = nullptr;
};

std::wstring ProgramPath() {
  std::wstring path(MAX_PATH, L'\0');
  for (;;) {
    DWORD n = ::GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (n == 0) return L"";
    if (n < path.size()) {
      path.resize(n);
      return path;
    }
    path.resize(path.size() * 2);
  }
}

std::string Utf8(const wchar_t* w) {
  if (!w || !*w) return "";
  int n = ::WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  std::string out(n > 0 ? n - 1 : 0, '\0');
  if (n > 1) ::WideCharToMultiByte(CP_UTF8, 0, w, -1, out.data(), n, nullptr, nullptr);
  return out;
}

// A rule's program may name an environment variable (%USERPROFILE%\...).
std::wstring Expanded(const wchar_t* s) {
  if (!s || !*s) return L"";
  DWORD n = ::ExpandEnvironmentStringsW(s, nullptr, 0);
  if (n == 0) return s;
  std::wstring out(n, L'\0');
  ::ExpandEnvironmentStringsW(s, out.data(), n);
  out.resize(n - 1);
  return out;
}

bool SamePath(const std::wstring& a, const std::wstring& b) {
  return ::CompareStringOrdinal(a.c_str(), -1, b.c_str(), -1, TRUE) == CSTR_EQUAL;
}

bool ContainsNameCaseInsensitive(const std::vector<std::wstring>& names, const std::wstring& target) {
  for (const auto& name : names) {
    if (SamePath(name, target)) return true;
  }
  return false;
}

// The firewall's profile for a network's category.
long ProfileOf(NLM_NETWORK_CATEGORY category) {
  switch (category) {
    case NLM_NETWORK_CATEGORY_PRIVATE:
      return NET_FW_PROFILE2_PRIVATE;
    case NLM_NETWORK_CATEGORY_DOMAIN_AUTHENTICATED:
      return NET_FW_PROFILE2_DOMAIN;
    default:
      return NET_FW_PROFILE2_PUBLIC;
  }
}

// The profiles where an enabled inbound rule of this program allows, or blocks, TCP and UDP.
struct ProgramRules {
  long allow_tcp = 0, allow_udp = 0, block = 0;
};

bool AllPorts(BSTR ports) {
  return !ports || !ports[0] || wcscmp(ports, L"*") == 0;
}

ProgramRules RulesOf(INetFwPolicy2* policy, const std::wstring& self) {
  ProgramRules out;
  ComPtr<INetFwRules> rules;
  ComPtr<IUnknown> unknown;
  ComPtr<IEnumVARIANT> each;
  if (FAILED(policy->get_Rules(&rules)) || FAILED(rules->get__NewEnum(&unknown)) || FAILED(unknown.As(&each))) {
    return out;
  }
  VARIANT v;
  VariantInit(&v);
  ULONG fetched = 0;
  while (each->Next(1, &v, &fetched) == S_OK) {
    ComPtr<INetFwRule> rule;
    if (v.vt == VT_DISPATCH && v.pdispVal && SUCCEEDED(v.pdispVal->QueryInterface(IID_PPV_ARGS(&rule)))) {
      BSTR app = nullptr;
      BSTR ports = nullptr;
      VARIANT_BOOL enabled = VARIANT_FALSE;
      NET_FW_RULE_DIRECTION direction = NET_FW_RULE_DIR_OUT;
      NET_FW_ACTION action = NET_FW_ACTION_BLOCK;
      long profiles = 0, protocol = 0;
      if (SUCCEEDED(rule->get_ApplicationName(&app)) && app && SamePath(Expanded(app), self) &&
          SUCCEEDED(rule->get_Enabled(&enabled)) && enabled == VARIANT_TRUE &&
          SUCCEEDED(rule->get_Direction(&direction)) && direction == NET_FW_RULE_DIR_IN &&
          SUCCEEDED(rule->get_Action(&action)) && SUCCEEDED(rule->get_Profiles(&profiles)) &&
          SUCCEEDED(rule->get_Protocol(&protocol))) {
        const bool all_ports = SUCCEEDED(rule->get_LocalPorts(&ports)) && AllPorts(ports);
        const bool tcp = protocol == NET_FW_IP_PROTOCOL_TCP || protocol == NET_FW_IP_PROTOCOL_ANY;
        const bool udp = protocol == NET_FW_IP_PROTOCOL_UDP || protocol == NET_FW_IP_PROTOCOL_ANY;
        if (action == NET_FW_ACTION_ALLOW) {
          if (all_ports) {
            if (tcp) out.allow_tcp |= profiles;
            if (udp) out.allow_udp |= profiles;
          }
        } else if (tcp || udp) {
          out.block |= profiles;
        }
      }
      if (ports) SysFreeString(ports);
      if (app) SysFreeString(app);
    }
    VariantClear(&v);
  }
  return out;
}

}  // namespace

std::vector<FirewallNetwork> FirewallStatus() {
  std::vector<FirewallNetwork> out;
  // COM runs on the window's thread (main.cpp), where the method channel calls this.
  ComPtr<INetworkListManager> manager;
  ComPtr<IEnumNetworks> networks;
  if (FAILED(CoCreateInstance(__uuidof(NetworkListManager), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&manager))) ||
      FAILED(manager->GetNetworks(NLM_ENUM_NETWORK_CONNECTED, &networks))) {
    return out;
  }
  ComPtr<INetFwPolicy2> policy;
  const bool known = SUCCEEDED(CoCreateInstance(__uuidof(NetFwPolicy2), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&policy)));
  const ProgramRules rules = known ? RulesOf(policy.Get(), ProgramPath()) : ProgramRules{};

  ComPtr<INetwork> network;
  ULONG fetched = 0;
  while (networks->Next(1, &network, &fetched) == S_OK) {
    BSTR name = nullptr;
    NLM_NETWORK_CATEGORY category = NLM_NETWORK_CATEGORY_PUBLIC;
    network->GetName(&name);
    network->GetCategory(&category);
    FirewallNetwork n;
    n.name = Utf8(name);
    if (name) SysFreeString(name);
    n.category = category == NLM_NETWORK_CATEGORY_PRIVATE                ? "private"
                 : category == NLM_NETWORK_CATEGORY_DOMAIN_AUTHENTICATED ? "domain"
                                                                         : "public";
    if (known) {
      const long profile = ProfileOf(category);
      const auto type = static_cast<NET_FW_PROFILE_TYPE2>(profile);
      VARIANT_BOOL on = VARIANT_TRUE, shields_up = VARIANT_FALSE;
      policy->get_FirewallEnabled(type, &on);
      policy->get_BlockAllInboundTraffic(type, &shields_up);
      n.allowed = on == VARIANT_FALSE ||
                  (shields_up == VARIANT_FALSE && (rules.allow_tcp & profile) && (rules.allow_udp & profile) &&
                   !(rules.block & profile));
    }
    out.push_back(n);
    network.Reset();
  }
  return out;
}

FirewallElevationRequest BuildFirewallElevationRequest(const std::wstring& self_path) {
  return FirewallElevationRequest{self_path, L"--allow-firewall"};
}

bool IsFirewallAllowCommand(int argc, wchar_t* const* argv) {
  return argc == 2 && argv != nullptr && argv[1] != nullptr && std::wcscmp(argv[1], L"--allow-firewall") == 0;
}

FirewallCleanupPlan PlanFirewallCleanup(const std::vector<ExistingFirewallRule>& rules,
                                        const std::wstring& self_path) {
  FirewallCleanupPlan plan;
  if (self_path.empty()) return plan;

  std::vector<bool> self_inbound(rules.size(), false);
  std::vector<std::wstring> other_names;
  for (size_t i = 0; i < rules.size(); ++i) {
    const ExistingFirewallRule& r = rules[i];
    if (r.inbound && !r.app_path.empty() && SamePath(Expanded(r.app_path.c_str()), self_path)) {
      self_inbound[i] = true;
    } else if (!r.name.empty()) {
      other_names.push_back(r.name);
    }
  }

  // Delete every exclusive inbound rule for self_path; if a rule shares its name with another
  // program or outbound rule, disable it instead when it blocks (#376).
  for (size_t i = 0; i < rules.size(); ++i) {
    if (!self_inbound[i]) continue;
    const ExistingFirewallRule& r = rules[i];
    if (!r.name.empty() && !ContainsNameCaseInsensitive(other_names, r.name)) {
      plan.remove_names.push_back(r.name);
    } else if (r.enabled && !r.allow) {
      plan.disable_indices.push_back(i);
    }
  }
  return plan;
}

bool FirewallApplyAllow() {
  const std::wstring self = ProgramPath();
  if (self.empty()) return false;

  ComPtr<INetFwPolicy2> policy;
  ComPtr<INetFwRules> rules;
  ComPtr<IUnknown> unknown;
  ComPtr<IEnumVARIANT> each;
  if (FAILED(::CoCreateInstance(__uuidof(NetFwPolicy2), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&policy))) ||
      FAILED(policy->get_Rules(&rules)) || FAILED(rules->get__NewEnum(&unknown)) ||
      FAILED(unknown.As(&each))) {
    return false;
  }

  // Snapshot all rules first: mutating INetFwRules while enumerating invalidates iteration.
  std::vector<ExistingFirewallRule> existing;
  std::vector<ComPtr<INetFwRule>> com_rules;
  VARIANT v;
  ::VariantInit(&v);
  ULONG fetched = 0;
  while (each->Next(1, &v, &fetched) == S_OK) {
    ComPtr<INetFwRule> rule;
    if (v.vt == VT_DISPATCH && v.pdispVal && SUCCEEDED(v.pdispVal->QueryInterface(IID_PPV_ARGS(&rule)))) {
      ExistingFirewallRule item;
      BSTR name = nullptr;
      BSTR app = nullptr;
      VARIANT_BOOL enabled = VARIANT_FALSE;
      NET_FW_RULE_DIRECTION direction = NET_FW_RULE_DIR_OUT;
      NET_FW_ACTION action = NET_FW_ACTION_BLOCK;
      if (SUCCEEDED(rule->get_Name(&name)) && name) item.name = name;
      if (SUCCEEDED(rule->get_ApplicationName(&app)) && app) item.app_path = app;
      if (SUCCEEDED(rule->get_Direction(&direction))) item.inbound = direction == NET_FW_RULE_DIR_IN;
      if (SUCCEEDED(rule->get_Enabled(&enabled))) item.enabled = enabled == VARIANT_TRUE;
      if (SUCCEEDED(rule->get_Action(&action))) item.allow = action == NET_FW_ACTION_ALLOW;
      if (name) ::SysFreeString(name);
      if (app) ::SysFreeString(app);
      existing.push_back(std::move(item));
      com_rules.push_back(std::move(rule));
    }
    ::VariantClear(&v);
  }

  const FirewallCleanupPlan plan = PlanFirewallCleanup(existing, self);
  for (const auto& name : plan.remove_names) {
    ScopedBstr b_name(name);
    if (b_name) rules->Remove(b_name.get());
  }
  for (size_t idx : plan.disable_indices) {
    com_rules[idx]->put_Enabled(VARIANT_FALSE);
  }

  ComPtr<INetFwRule> allow_rule;
  ScopedBstr rule_name(L"medXfer");
  ScopedBstr app_name(self);
  if (!rule_name || !app_name ||
      FAILED(::CoCreateInstance(__uuidof(NetFwRule), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&allow_rule))) ||
      FAILED(allow_rule->put_Name(rule_name.get())) ||
      FAILED(allow_rule->put_ApplicationName(app_name.get())) ||
      FAILED(allow_rule->put_Direction(NET_FW_RULE_DIR_IN)) ||
      FAILED(allow_rule->put_Action(NET_FW_ACTION_ALLOW)) ||
      FAILED(allow_rule->put_Protocol(NET_FW_IP_PROTOCOL_ANY)) ||
      FAILED(allow_rule->put_Profiles(NET_FW_PROFILE2_ALL)) ||
      FAILED(allow_rule->put_Enabled(VARIANT_TRUE)) ||
      FAILED(rules->Add(allow_rule.Get()))) {
    return false;
  }
  return true;
}

winrt::fire_and_forget FirewallAllowWithRunner(std::shared_ptr<std::atomic<bool>> alive,
                                               std::function<bool()> runner,
                                               std::function<void(bool allowed)> done) {
  winrt::apartment_context ui;
  CO_MTA_USAGE_COOKIE mta = nullptr;
  struct MtaGuard {
    CO_MTA_USAGE_COOKIE& cookie;
    ~MtaGuard() {
      if (cookie) ::CoDecrementMTAUsage(cookie);
    }
  } mta_guard{mta};
  bool ok = false;
  bool marshaled = true;
  try {
    co_await winrt::resume_background();
    // Ensure threadpool threads belong to an MTA so IContextCallback can marshal back to ui (#325).
    (void)::CoIncrementMTAUsage(&mta);
    if (alive && !alive->load()) co_return;
    ok = runner ? runner() : false;
    if (alive && !alive->load()) co_return;
    co_await ui;
  } catch (...) {
    marshaled = false;
  }
  if (!marshaled || (alive && !alive->load())) co_return;
  if (done) done(ok);
}

winrt::fire_and_forget FirewallAllowAsync(HWND owner,
                                          std::shared_ptr<std::atomic<bool>> alive,
                                          std::function<void(bool allowed)> done) {
  static std::atomic<bool> in_flight{false};
  if (in_flight.exchange(true)) {
    if (done) done(false);
    return {};
  }
  auto release = std::shared_ptr<void>(nullptr, [](void*) { in_flight.store(false); });
  return FirewallAllowWithRunner(
      std::move(alive),
      [owner, release = std::move(release)]() -> bool {
        (void)release;
        const FirewallElevationRequest req = BuildFirewallElevationRequest(ProgramPath());
        if (req.file.empty()) return false;

        bool allowed = false;
        // ShellExecuteExW needs an STA apartment off the Flutter UI thread while waiting for UAC.
        std::thread worker([&]() {
          const HRESULT com = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
          SHELLEXECUTEINFOW info{};
          info.cbSize = sizeof(info);
          info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
          info.hwnd = owner;
          info.lpVerb = L"runas";
          info.lpFile = req.file.c_str();
          info.lpParameters = req.parameters.c_str();
          info.nShow = SW_HIDE;
          if (::ShellExecuteExW(&info) && info.hProcess) {
            const DWORD waited = ::WaitForSingleObject(info.hProcess, 30000);
            DWORD code = 1;
            allowed = waited == WAIT_OBJECT_0 && ::GetExitCodeProcess(info.hProcess, &code) && code == 0;
            ::CloseHandle(info.hProcess);
          }
          if (SUCCEEDED(com)) ::CoUninitialize();
        });
        worker.join();
        return allowed;
      },
      std::move(done));
}
