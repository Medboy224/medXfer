#ifndef RUNNER_WIFI_JOIN_STATE_H_
#define RUNNER_WIFI_JOIN_STATE_H_

#include <atomic>
#include <chrono>
#include <cstdint>
#include <string>

// Shared lifetime and cancellation state for WifiJoin coroutines (#379, H-20).
struct WifiJoinLife {
  std::atomic<bool> alive{true};
  std::atomic<uint64_t> gen{0};
  // Distinguishes Leave() from a superseding Join() so an obsolete Join does not undo the new one.
  std::atomic<bool> joining{false};

  bool Active(uint64_t my_gen) const noexcept {
    return alive.load() && gen.load() == my_gen;
  }

  bool ShouldCleanupOnCancel() const noexcept {
    return !joining.load();
  }
};

// Scans for and connects to a profile until deadline or active() turns false (#379, H-20).
template <typename ActiveFn, typename ConnectedFn, typename VisibleFn, typename ScanFn,
          typename ConnectFn, typename SleepFn, typename NowFn>
bool ConnectWithinLoop(ActiveFn active, ConnectedFn is_connected, VisibleFn is_visible, ScanFn scan,
                       ConnectFn connect, SleepFn sleep_fn, NowFn now_fn,
                       std::chrono::steady_clock::time_point until, int& attempts) {
  while (active() && !is_connected() && now_fn() < until) {
    auto listed = now_fn() + std::chrono::seconds(4);
    if (!is_visible()) scan();
    while (active() && !is_visible() && now_fn() < listed && now_fn() < until) {
      sleep_fn(std::chrono::milliseconds(250));
    }
    if (!active()) break;
    if (!connect()) break;
    ++attempts;
    auto attempt = now_fn() + std::chrono::seconds(6);
    while (active() && !is_connected() && now_fn() < attempt && now_fn() < until) {
      sleep_fn(std::chrono::milliseconds(250));
    }
  }
  return active() && is_connected();
}

// What the card is doing when a rejoin looks at it.
enum class CardNow { kDisconnected, kConnecting, kConnected };

// What a rejoin does about it (#423).
enum class RejoinMove {
  kStay,       // on the joined network already
  kLeaveBe,    // a connection under way, the user's or Windows': never cut
  kUserChose,  // on a network the user chose: given back to the app, which gives up the joined one
  kTry,        // off it, by Windows' own choice (#346) or a cut: joined again
};

// The rejoin's move: [connected] is the profile the card is on ("" for none), [ours] the joined
// network's, [by_user] whether the user chose the network it is on (Windows' own are "auto").
inline RejoinMove RejoinMoveFor(CardNow now, const std::wstring& connected, const std::wstring& ours,
                                bool by_user) {
  if (now == CardNow::kConnecting) return RejoinMove::kLeaveBe;
  if (now == CardNow::kConnected && connected == ours) return RejoinMove::kStay;
  if (now == CardNow::kConnected && by_user) return RejoinMove::kUserChose;
  return RejoinMove::kTry;
}

// Whether leaving the joined network takes the card back: only when it is on that network, or
// on none. On a network the user chose since, or connecting to one, it stays there (#423).
inline bool LeaveTakesCard(CardNow now, const std::wstring& connected, const std::wstring& ours) {
  return now != CardNow::kConnecting && (connected.empty() || connected == ours);
}

// Prefix of every per-user Wi-Fi profile created by medXfer (#426).
inline constexpr wchar_t kMedxferProfilePrefix[] = L"medXfer ";

// Whether a stored Windows Wi-Fi profile is a stale medXfer profile safe to delete at startup
// (#426): strictly per-user (never all-users or group-policy), prefixed with "medXfer " followed
// by a non-empty SSID, and never while connecting or currently connected to that profile.
inline bool ShouldDeleteStaleProfile(const std::wstring& name, bool is_per_user, bool is_group_policy,
                                     CardNow now, const std::wstring& connected) {
  if (!is_per_user || is_group_policy) return false;
  if (now == CardNow::kConnecting) return false;
  constexpr size_t kPrefixLen = (sizeof(kMedxferProfilePrefix) / sizeof(wchar_t)) - 1;
  if (name.size() <= kPrefixLen || name.compare(0, kPrefixLen, kMedxferProfilePrefix) != 0) {
    return false;
  }
  if (now == CardNow::kConnected && connected == name) return false;
  return true;
}

#endif  // RUNNER_WIFI_JOIN_STATE_H_
