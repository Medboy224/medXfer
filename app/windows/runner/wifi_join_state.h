#ifndef RUNNER_WIFI_JOIN_STATE_H_
#define RUNNER_WIFI_JOIN_STATE_H_

#include <atomic>
#include <chrono>
#include <cstdint>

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

#endif  // RUNNER_WIFI_JOIN_STATE_H_
