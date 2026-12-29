#include "wifi_join.h"

// winsock2 before windows.h: iphlpapi needs it.
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <wlanapi.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <thread>
#include <vector>

namespace {

// An open handle to Windows' Wi-Fi service, closed at the end of its scope.
class Wlan {
 public:
  Wlan() {
    DWORD version = 0;
    if (WlanOpenHandle(2, nullptr, &version, &h_) != ERROR_SUCCESS) h_ = nullptr;
  }
  ~Wlan() {
    if (h_) WlanCloseHandle(h_, nullptr);
  }
  HANDLE get() const { return h_; }

  // The computer's Wi-Fi card: the one connected, else the first. Wi-Fi Direct's virtual
  // interfaces are not listed.
  std::optional<GUID> Card() const {
    if (!h_) return std::nullopt;
    WLAN_INTERFACE_INFO_LIST* list = nullptr;
    if (WlanEnumInterfaces(h_, nullptr, &list) != ERROR_SUCCESS || !list) return std::nullopt;
    std::optional<GUID> card;
    for (DWORD i = 0; i < list->dwNumberOfItems; i++) {
      if (!card || list->InterfaceInfo[i].isState == wlan_interface_state_connected) card = list->InterfaceInfo[i].InterfaceGuid;
      if (list->InterfaceInfo[i].isState == wlan_interface_state_connected) break;
    }
    WlanFreeMemory(list);
    return card;
  }

  bool RadioOn(const GUID& card) const {
    DWORD size = 0;
    WLAN_RADIO_STATE* state = nullptr;
    if (WlanQueryInterface(h_, &card, wlan_intf_opcode_radio_state, nullptr, &size, reinterpret_cast<void**>(&state), nullptr) != ERROR_SUCCESS) {
      return true;  // not said: Windows refuses the connection if it is off
    }
    bool on = false;
    for (DWORD i = 0; i < state->dwNumberOfPhys; i++) {
      on |= state->PhyRadioState[i].dot11SoftwareRadioState == dot11_radio_state_on &&
            state->PhyRadioState[i].dot11HardwareRadioState == dot11_radio_state_on;
    }
    WlanFreeMemory(state);
    return on;
  }

  // Whether the card joins 5 GHz: 802.11a, ac or ax among its kinds.
  bool Has5GHz(const GUID& card) const {
    WLAN_INTERFACE_CAPABILITY* cap = nullptr;
    if (WlanGetInterfaceCapability(h_, &card, nullptr, &cap) != ERROR_SUCCESS || !cap) return false;
    bool five = false;
    for (DWORD i = 0; i < cap->dwNumberOfSupportedPhys && i < WLAN_MAX_PHY_INDEX; i++) {
      auto t = cap->dot11PhyTypes[i];
      five |= t == dot11_phy_type_ofdm || t == dot11_phy_type_vht || t == dot11_phy_type_he;
    }
    WlanFreeMemory(cap);
    return five;
  }

  // What the card is doing; when connected, its profile and whether the user chose it (Windows'
  // own connections are "auto").
  CardNow Now(const GUID& card, std::wstring& connected, bool& by_user) const {
    connected.clear();
    by_user = false;
    DWORD size = 0;
    WLAN_INTERFACE_STATE* s = nullptr;
    if (WlanQueryInterface(h_, &card, wlan_intf_opcode_interface_state, nullptr, &size, reinterpret_cast<void**>(&s), nullptr) == ERROR_SUCCESS && s) {
      const WLAN_INTERFACE_STATE state = *s;
      WlanFreeMemory(s);
      if (state == wlan_interface_state_associating || state == wlan_interface_state_discovering ||
          state == wlan_interface_state_authenticating) {
        return CardNow::kConnecting;
      }
    }
    WLAN_CONNECTION_ATTRIBUTES* c = nullptr;
    size = 0;
    if (WlanQueryInterface(h_, &card, wlan_intf_opcode_current_connection, nullptr, &size, reinterpret_cast<void**>(&c), nullptr) != ERROR_SUCCESS || !c) {
      return CardNow::kDisconnected;
    }
    CardNow now = CardNow::kDisconnected;
    if (c->isState == wlan_interface_state_connected) {
      now = CardNow::kConnected;
      connected = c->strProfileName;
      by_user = c->wlanConnectionMode != wlan_connection_mode_auto;
    }
    WlanFreeMemory(c);
    return now;
  }

  // The profile of the network the card is connected to; empty for none.
  std::wstring Connected(const GUID& card) const {
    DWORD size = 0;
    WLAN_CONNECTION_ATTRIBUTES* c = nullptr;
    if (WlanQueryInterface(h_, &card, wlan_intf_opcode_current_connection, nullptr, &size, reinterpret_cast<void**>(&c), nullptr) != ERROR_SUCCESS) {
      return L"";
    }
    std::wstring profile = c->isState == wlan_interface_state_connected ? c->strProfileName : L"";
    WlanFreeMemory(c);
    return profile;
  }

  uint32_t Frequency(const GUID& card) const {
    DWORD size = 0;
    ULONG* channel = nullptr;
    if (WlanQueryInterface(h_, &card, wlan_intf_opcode_channel_number, nullptr, &size, reinterpret_cast<void**>(&channel), nullptr) != ERROR_SUCCESS) {
      return 0;
    }
    ULONG ch = *channel;
    WlanFreeMemory(channel);
    if (ch == 14) return 2484;
    return ch < 14 ? 2407 + 5 * ch : 5000 + 5 * ch;
  }

  // Whether Windows' list of networks around has [ssid]: a network created a second ago is
  // not in it yet, and joining it fails at once (« network not available », 17 November 2026).
  bool Visible(const GUID& card, const std::string& ssid) const {
    WLAN_AVAILABLE_NETWORK_LIST* list = nullptr;
    if (WlanGetAvailableNetworkList(h_, &card, 0, nullptr, &list) != ERROR_SUCCESS || !list) return false;
    bool seen = false;
    for (DWORD i = 0; i < list->dwNumberOfItems && !seen; i++) {
      const DOT11_SSID& s = list->Network[i].dot11Ssid;
      seen = s.uSSIDLength == ssid.size() && std::memcmp(s.ucSSID, ssid.data(), ssid.size()) == 0;
    }
    WlanFreeMemory(list);
    return seen;
  }

  // When [ssid] last answered, as a FILETIME count (FileTimeNow); 0 for never. Visible's list
  // keeps a network gone for about 2 minutes; this tells it from one heard since a scan (#423).
  uint64_t LastSeen(const GUID& card, const std::string& ssid) const {
    WLAN_BSS_LIST* bss = nullptr;
    if (WlanGetNetworkBssList(h_, &card, nullptr, dot11_BSS_type_any, FALSE, nullptr, &bss) != ERROR_SUCCESS || !bss) {
      return 0;
    }
    uint64_t last = 0;
    for (DWORD i = 0; i < bss->dwNumberOfItems; i++) {
      const DOT11_SSID& s = bss->wlanBssEntries[i].dot11Ssid;
      if (s.uSSIDLength == ssid.size() && std::memcmp(s.ucSSID, ssid.data(), ssid.size()) == 0) {
        last = std::max<uint64_t>(last, bss->wlanBssEntries[i].ullHostTimestamp);
      }
    }
    WlanFreeMemory(bss);
    return last;
  }

  // A scan for [ssid] alone: quicker to find a new network, a 5 GHz one above all.
  void Scan(const GUID& card, const std::string& ssid) const {
    DOT11_SSID s{};
    s.uSSIDLength = static_cast<ULONG>(std::min<size_t>(ssid.size(), DOT11_SSID_MAX_LENGTH));
    std::memcpy(s.ucSSID, ssid.data(), s.uSSIDLength);
    WlanScan(h_, &card, &s, nullptr, nullptr);
  }

  bool Connect(const GUID& card, const std::wstring& profile) const {
    WLAN_CONNECTION_PARAMETERS p{};
    p.wlanConnectionMode = wlan_connection_mode_profile;
    p.strProfile = profile.c_str();
    p.dot11BssType = dot11_BSS_type_infrastructure;
    return WlanConnect(h_, &card, &p, nullptr) == ERROR_SUCCESS;
  }

 private:
  HANDLE h_ = nullptr;
};

std::wstring Wide(const std::string& s) {
  if (s.empty()) return L"";
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
  return w;
}

std::string Narrow(const wchar_t* w) {
  int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  if (n <= 1) return "";
  std::string s(n - 1, '\0');
  WideCharToMultiByte(CP_UTF8, 0, w, -1, s.data(), n, nullptr, nullptr);
  return s;
}

std::string Xml(const std::string& s) {
  std::string out;
  for (char c : s) {
    switch (c) {
      case '&': out += "&amp;"; break;
      case '<': out += "&lt;"; break;
      case '>': out += "&gt;"; break;
      case '"': out += "&quot;"; break;
      case '\'': out += "&apos;"; break;
      default: out += c;
    }
  }
  return out;
}

// A profile of this user's for [ssid]: joined only when the app asks (manual), its passphrase
// in clear for Windows to protect when it stores it.
std::string Profile(const std::string& name, const std::string& ssid, const std::string& passphrase, int security) {
  std::string hex;
  for (unsigned char c : ssid) {
    char t[3];
    std::snprintf(t, sizeof(t), "%02X", c);
    hex += t;
  }
  // WPA3 transition networks take WPA2 too.
  const char* auth = security == 3 ? "WPA3SAE" : "WPA2PSK";
  return "<?xml version=\"1.0\"?>"
         "<WLANProfile xmlns=\"http://www.microsoft.com/networking/WLAN/profile/v1\">"
         "<name>" + Xml(name) + "</name>"
         "<SSIDConfig><SSID><hex>" + hex + "</hex><name>" + Xml(ssid) + "</name></SSID></SSIDConfig>"
         "<connectionType>ESS</connectionType><connectionMode>manual</connectionMode>"
         "<MSM><security><authEncryption><authentication>" + auth + "</authentication><encryption>AES</encryption>"
         "<useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected>"
         "<keyMaterial>" + Xml(passphrase) + "</keyMaterial></sharedKey></security></MSM>"
         "</WLANProfile>";
}

// The card's IPv4 address, once the network's address server gave it one.
std::optional<JoinedNetwork> AddressOf(const GUID& card) {
  NET_LUID luid{};
  if (ConvertInterfaceGuidToLuid(&card, &luid) != NO_ERROR) return std::nullopt;
  NET_IFINDEX index = 0;
  if (ConvertInterfaceLuidToIndex(&luid, &index) != NO_ERROR) return std::nullopt;
  ULONG size = 16 * 1024;
  std::vector<unsigned char> buffer(size);
  auto* list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
  ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
  ULONG rc = GetAdaptersAddresses(AF_INET, flags, nullptr, list, &size);
  if (rc == ERROR_BUFFER_OVERFLOW) {
    buffer.resize(size);
    list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
    rc = GetAdaptersAddresses(AF_INET, flags, nullptr, list, &size);
  }
  if (rc != NO_ERROR) return std::nullopt;
  for (auto* a = list; a; a = a->Next) {
    if (a->IfIndex != index) continue;
    for (auto* u = a->FirstUnicastAddress; u; u = u->Next) {
      char text[INET_ADDRSTRLEN] = {};
      inet_ntop(AF_INET, &reinterpret_cast<sockaddr_in*>(u->Address.lpSockaddr)->sin_addr, text, sizeof(text));
      std::string address(text);
      if (address.rfind("169.254.", 0) == 0) continue;  // none served yet
      JoinedNetwork j;
      j.name = Narrow(a->FriendlyName);
      j.index = index;
      j.address = address;
      j.prefix = u->OnLinkPrefixLength;
      return j;
    }
  }
  return std::nullopt;
}

// The time as Wlan::LastSeen counts it: 100 ns intervals since 1601.
uint64_t FileTimeNow() {
  FILETIME ft;
  GetSystemTimeAsFileTime(&ft);
  return (static_cast<uint64_t>(ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
}

// Connects [card] to [profile] by [until]: [ssid] scanned for until Windows lists it, then
// joined; a failed attempt (Windows gone back to another network) tried again. Whether on it.
bool ConnectWithin(const Wlan& wlan, const GUID& card, const std::wstring& profile, const std::string& ssid,
                   const WifiJoinLife& life, uint64_t my_gen,
                   std::chrono::steady_clock::time_point until, int& attempts) {
  return ConnectWithinLoop(
      [&]() { return life.Active(my_gen); },
      [&]() { return wlan.Connected(card) == profile; },
      [&]() { return wlan.Visible(card, ssid); },
      [&]() { wlan.Scan(card, ssid); },
      [&]() { return wlan.Connect(card, profile); },
      [](std::chrono::milliseconds d) { std::this_thread::sleep_for(d); },
      []() { return std::chrono::steady_clock::now(); },
      until, attempts);
}

}  // namespace

WifiBandMask OwnWifiBands() {
  Wlan wlan;
  auto card = wlan.Card();
  if (!card) return {};
  // Wi-Fi off: no network joined, and none created either, the group needing Wi-Fi (#219).
  if (!wlan.RadioOn(*card)) return {};
  WifiBandMask m;
  m.create = 1;
  m.join = 1 | (wlan.Has5GHz(*card) ? 2 : 0);
  return m;
}

int CleanupStaleWifiProfiles() {
  Wlan wlan;
  if (!wlan.get()) return 0;
  WLAN_INTERFACE_INFO_LIST* ifaces = nullptr;
  if (WlanEnumInterfaces(wlan.get(), nullptr, &ifaces) != ERROR_SUCCESS || !ifaces) return 0;
  int removed = 0;
  for (DWORD i = 0; i < ifaces->dwNumberOfItems; ++i) {
    const GUID& card = ifaces->InterfaceInfo[i].InterfaceGuid;
    std::wstring connected;
    bool by_user = false;
    const CardNow now = wlan.Now(card, connected, by_user);
    WLAN_PROFILE_INFO_LIST* profiles = nullptr;
    if (WlanGetProfileList(wlan.get(), &card, nullptr, &profiles) != ERROR_SUCCESS || !profiles) continue;
    for (DWORD j = 0; j < profiles->dwNumberOfItems; ++j) {
      const WLAN_PROFILE_INFO& info = profiles->ProfileInfo[j];
      const std::wstring name(info.strProfileName);
      const bool is_per_user = (info.dwFlags & WLAN_PROFILE_USER) != 0;
      const bool is_group_policy = (info.dwFlags & WLAN_PROFILE_GROUP_POLICY) != 0;
      if (!ShouldDeleteStaleProfile(name, is_per_user, is_group_policy, now, connected)) continue;
      if (WlanDeleteProfile(wlan.get(), &card, name.c_str(), nullptr) == ERROR_SUCCESS) {
        ++removed;
      }
    }
    WlanFreeMemory(profiles);
  }
  WlanFreeMemory(ifaces);
  if (removed > 0) {
    std::fprintf(stderr, "wifi: cleaned %d stale profile(s)\n", removed);
  }
  return removed;
}

WifiJoin::~WifiJoin() {
  life_->alive.store(false);
  Leave();
}

winrt::fire_and_forget WifiJoin::Join(std::string ssid, std::string passphrase, int security, char band,
                                      std::function<void(std::optional<std::string> error, JoinedNetwork joined)> done) {
  try {
    co_await JoinAsync(std::move(ssid), std::move(passphrase), security, band, std::move(done));
  } catch (...) {
  }
}

winrt::Windows::Foundation::IAsyncAction WifiJoin::JoinAsync(std::string ssid, std::string passphrase, int security, char band,
                                                             std::function<void(std::optional<std::string> error, JoinedNetwork joined)> done) {
  winrt::apartment_context ui;
  auto life = life_;
  life->joining.store(true);
  LeaveCurrent(false);
  const uint64_t my_gen = ++life->gen;
  std::wstring profile = std::wstring(kMedxferProfilePrefix) + Wide(ssid);
  std::wstring previous;
  GUID card{};
  std::optional<std::string> error;
  JoinedNetwork joined;
  bool profile_set = false;
  bool cleaned_up = false;
  try {
    co_await winrt::resume_background();
    if (life->Active(my_gen)) {
      Wlan wlan;
      auto found = wlan.Card();
      if (!wlan.get() || !found) {
        error = "no_wifi";
      } else if (card = *found; !wlan.RadioOn(card)) {
        error = "wifi_off";
      } else if (band == '5' && !wlan.Has5GHz(card)) {
        error = "no_band";
      } else {
        previous = wlan.Connected(card);
        DWORD reason = 0;
        auto xml = Wide(Profile(Narrow(profile.c_str()), ssid, passphrase, security));
        if (WlanSetProfile(wlan.get(), &card, WLAN_PROFILE_USER, xml.c_str(), nullptr, TRUE, nullptr, &reason) != ERROR_SUCCESS) {
          error = "join_failed";
        } else {
          profile_set = true;
          int attempts = 0;
          ConnectWithin(wlan, card, profile, ssid, *life, my_gen,
                        std::chrono::steady_clock::now() + std::chrono::seconds(20), attempts);
          std::fprintf(stderr, "wifi: join %s, %d attempt(s)\n", wlan.Connected(card) == profile ? "done" : "failed", attempts);
          if (!life->Active(my_gen)) {
            if (life->ShouldCleanupOnCancel()) {
              WlanDisconnect(wlan.get(), &card, nullptr);
              WlanDeleteProfile(wlan.get(), &card, profile.c_str(), nullptr);
              if (!previous.empty()) wlan.Connect(card, previous);
              cleaned_up = true;
            }
          } else if (wlan.Connected(card) != profile) {
            error = "join_failed";
          } else {
            auto until = std::chrono::steady_clock::now() + std::chrono::seconds(15);
            std::optional<JoinedNetwork> got;
            while (life->Active(my_gen) && !(got = AddressOf(card)) && std::chrono::steady_clock::now() < until) {
              std::this_thread::sleep_for(std::chrono::milliseconds(250));
            }
            if (!life->Active(my_gen)) {
              if (life->ShouldCleanupOnCancel()) {
                WlanDisconnect(wlan.get(), &card, nullptr);
                WlanDeleteProfile(wlan.get(), &card, profile.c_str(), nullptr);
                if (!previous.empty()) wlan.Connect(card, previous);
                cleaned_up = true;
              }
            } else if (!got) {
              error = "no_address";
            } else {
              joined = *got;
              joined.frequency = wlan.Frequency(card);
            }
          }
        }
        if (error) {
          WlanDeleteProfile(wlan.get(), &card, profile.c_str(), nullptr);
          if (!previous.empty()) wlan.Connect(card, previous);
        }
      }
    }
  } catch (...) {
    if (!error) error = "join_failed";
  }
  co_await ui;
  if (!life->alive.load()) co_return;
  if (life->gen.load() != my_gen) {
    if (!error && profile_set && !cleaned_up && life->ShouldCleanupOnCancel()) {
      Wlan wlan;
      if (wlan.get()) {
        WlanDisconnect(wlan.get(), &card, nullptr);
        WlanDeleteProfile(wlan.get(), &card, profile.c_str(), nullptr);
        if (!previous.empty()) wlan.Connect(card, previous);
      }
    }
    done("cancelled", JoinedNetwork{});
    co_return;
  }
  life->joining.store(false);
  if (!error) {
    profile_ = profile;
    ssid_ = ssid;
    previous_ = previous;
    card_ = card;
  }
  done(error, joined);
}

winrt::fire_and_forget WifiJoin::Rejoin(std::function<void(std::string status)> done) {
  try {
    co_await RejoinAsync(std::move(done));
  } catch (...) {
  }
}

winrt::Windows::Foundation::IAsyncAction WifiJoin::RejoinAsync(std::function<void(std::string status)> done) {
  winrt::apartment_context ui;
  auto life = life_;
  const uint64_t my_gen = ++life->gen;
  const std::wstring profile = profile_;
  const std::string ssid = ssid_;
  const GUID card = card_;
  std::string status = "on";  // on the joined network, or none joined
  if (!profile.empty()) {
    try {
      co_await winrt::resume_background();
      if (life->Active(my_gen)) {
        Wlan wlan;
        // Looked at before each attempt: a connection the user starts meanwhile is never cut (#423).
        auto move = [&]() {
          std::wstring connected;
          bool by_user = false;
          const CardNow now = wlan.Now(card, connected, by_user);
          return RejoinMoveFor(now, connected, profile, by_user);
        };
        if (!wlan.get() || !wlan.RadioOn(card)) {
          status = "failed";
        } else if (const RejoinMove first = move(); first != RejoinMove::kTry) {
          status = first == RejoinMove::kStay ? "on" : first == RejoinMove::kLeaveBe ? "busy" : "user";
        } else {
          using clock = std::chrono::steady_clock;
          int attempts = 0;
          std::string stopped;
          // Around only when it answered since a scan of ours: Visible's list keeps one gone.
          uint64_t scanned = FileTimeNow();
          auto heard = [&]() { return wlan.LastSeen(card, ssid) >= scanned; };
          bool joined = ConnectWithinLoop(
              [&]() { return life->Active(my_gen); },
              [&]() { return wlan.Connected(card) == profile; },
              heard,
              [&]() {
                scanned = FileTimeNow();
                wlan.Scan(card, ssid);
              },
              [&]() {
                // A connection to a network not around fails, and cancels any other under way.
                if (!heard()) {
                  stopped = "gone";
                  return false;
                }
                switch (move()) {
                  case RejoinMove::kLeaveBe:
                    stopped = "busy";
                    return false;
                  case RejoinMove::kUserChose:
                    stopped = "user";
                    return false;
                  default:
                    return wlan.Connect(card, profile);
                }
              },
              [](std::chrono::milliseconds d) { std::this_thread::sleep_for(d); },
              []() { return clock::now(); },
              clock::now() + std::chrono::seconds(15), attempts);
          if (joined && life->Active(my_gen)) {
            auto until = clock::now() + std::chrono::seconds(10);
            while (life->Active(my_gen) && !AddressOf(card) && clock::now() < until) {
              std::this_thread::sleep_for(std::chrono::milliseconds(250));
            }
            joined = life->Active(my_gen) && AddressOf(card).has_value();
          }
          status = joined ? "joined" : !stopped.empty() ? stopped : heard() ? "failed" : "gone";
          std::fprintf(stderr, "wifi: rejoin %s, %d attempt(s)\n", status.c_str(), attempts);
        }
      }
    } catch (...) {
      status = "failed";
    }
    co_await ui;
    if (!life->alive.load()) co_return;
    if (life->gen.load() != my_gen) {
      done("failed");
      co_return;
    }
  }
  done(status);
}

void WifiJoin::Leave() { LeaveCurrent(true); }

void WifiJoin::LeaveCurrent(bool clear_joining) {
  if (clear_joining) life_->joining.store(false);
  ++life_->gen;
  if (profile_.empty()) return;
  Wlan wlan;
  if (wlan.get()) {
    std::wstring connected;
    bool by_user = false;
    const CardNow now = wlan.Now(card_, connected, by_user);
    const bool takes = LeaveTakesCard(now, connected, profile_);
    if (takes) WlanDisconnect(wlan.get(), &card_, nullptr);
    WlanDeleteProfile(wlan.get(), &card_, profile_.c_str(), nullptr);
    if (takes && !previous_.empty() && previous_ != profile_) wlan.Connect(card_, previous_);
  }
  profile_.clear();
  ssid_.clear();
  previous_.clear();
}
