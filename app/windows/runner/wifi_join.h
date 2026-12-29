#ifndef RUNNER_WIFI_JOIN_H_
#define RUNNER_WIFI_JOIN_H_

#include <atomic>
#include <cstdint>
#include <functional>
#include <guiddef.h>
#include <memory>
#include <optional>
#include <string>

#include <winrt/Windows.Foundation.h>

#include "wifi_join_state.h"

// The network another device created, joined by this computer itself (WP-D.3 of the J6d plan),
// as Android's WifiJoin.kt does: through Windows' Wi-Fi API (wlanapi), with a profile of this
// user's, no administrator rights. The profile is the app's for the time of the session: leaving
// deletes it, and the computer goes back to the network it was on.
struct JoinedNetwork {
  std::string name;  // the interface's
  uint32_t index = 0;
  std::string address;
  uint8_t prefix = 0;
  uint32_t frequency = 0;  // MHz
};

// The bands this computer creates a network on and joins one on (bit 0: 2.4 GHz, bit 1: 5 GHz),
// as the core's ble_server and ble_client take them. Its own network is at 2.4 GHz (probe WP-C.1);
// with Wi-Fi off, none is created or joined.
struct WifiBandMask {
  int create = 0;
  int join = 0;
};
WifiBandMask OwnWifiBands();

// Removes stale per-user "medXfer " Wi-Fi profiles left by earlier terminated runs (#426).
// Never touches all-users profiles, group-policy profiles, or an active connection.
int CleanupStaleWifiProfiles();

class WifiJoin {
 public:
  ~WifiJoin();

  // Joins [ssid]; [security] as the QR code gives it (1: WPA2, 2: WPA3 transition, 3: WPA3);
  // [band] '5' when the network is at 5 GHz, '2' at 2.4, 0 unknown. Errors: wifi_off, no_wifi,
  // no_band, join_failed, no_address. done is called on the calling thread, the window's.
  winrt::fire_and_forget Join(std::string ssid, std::string passphrase, int security, char band,
                              std::function<void(std::optional<std::string> error, JoinedNetwork joined)> done);
  void Leave();

  // Joins again the network joined last, if Windows left it (a cut, then another network
  // chosen by Windows: real test of 17 November 2026), its profile kept: within 15 s, and its
  // address within 10 more. Never cuts a connection under way, nor takes the card from a
  // network the user chose (#423). done, on the calling thread: "joined" (joined again), "on"
  // (still on it, or nothing joined), "busy" (a connection under way), "user" (on a network the
  // user chose), "gone" (not around any more), "failed".
  winrt::fire_and_forget Rejoin(std::function<void(std::string status)> done);

 private:
  winrt::Windows::Foundation::IAsyncAction JoinAsync(std::string ssid, std::string passphrase, int security, char band,
                                                     std::function<void(std::optional<std::string> error, JoinedNetwork joined)> done);
  winrt::Windows::Foundation::IAsyncAction RejoinAsync(std::function<void(std::string status)> done);
  void LeaveCurrent(bool clear_joining);

  std::wstring profile_;   // the app's profile, while joined
  std::string ssid_;       // its network's name, while joined
  std::wstring previous_;  // the profile of the network the computer was on
  GUID card_{};
  std::shared_ptr<WifiJoinLife> life_ = std::make_shared<WifiJoinLife>();
};

#endif  // RUNNER_WIFI_JOIN_H_
