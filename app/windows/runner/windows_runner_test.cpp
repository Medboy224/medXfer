#include "com_guard.h"
#include "wifi_join_state.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

int failures = 0;

void Check(bool cond, const char* name, const char* detail) {
  if (!cond) {
    std::fprintf(stderr, "FAIL %s: %s\n", name, detail);
    ++failures;
  }
}

void TestScopedComApartmentOrder() {
  // H-20a: COM objects created after ScopedComApartment must be destroyed before CoUninitialize.
  std::vector<std::string> events;
  auto track_order = [&](bool early) -> int {
    ScopedComApartment com([&]() { events.push_back("coinit"); return S_OK; },
                           [&]() { events.push_back("couninit"); });
    struct Tracked {
      std::vector<std::string>& log;
      ~Tracked() { log.push_back("destroy_object"); }
    };
    Tracked window{events};
    Check(com.ok(), "TestScopedComApartmentOrder", "COM init should succeed");
    if (early) return 1;
    return 0;
  };
  Check(track_order(false) == 0, "TestScopedComApartmentOrder", "normal return");
  Check(events == std::vector<std::string>{"coinit", "destroy_object", "couninit"},
        "TestScopedComApartmentOrder", "objects must be destroyed before CoUninitialize");
  events.clear();
  Check(track_order(true) == 1, "TestScopedComApartmentEarlyExit", "early return returns failure");
  Check(events == std::vector<std::string>{"coinit", "destroy_object", "couninit"},
        "TestScopedComApartmentEarlyExit", "early exit must destroy object before CoUninitialize");
}

void TestScopedDeferralAndExceptionSafety() {
  // H-20b: deferral is always completed even when a coroutine body throws, unless released.
  struct SharedDeferral {
    std::shared_ptr<int> count = std::make_shared<int>(0);
    void Complete() { ++(*count); }
  };
  SharedDeferral sd;
  bool caught = false;
  try {
    ScopedDeferral<SharedDeferral> guard(sd);
    throw std::runtime_error("winrt error");
  } catch (const std::exception&) {
    caught = true;
  }
  Check(caught && *sd.count == 1, "TestScopedDeferralException", "ScopedDeferral must Complete() once on unwind");
  SharedDeferral transferred;
  {
    ScopedDeferral<SharedDeferral> guard(transferred);
    SharedDeferral moved = guard.Release();
    Check(*moved.count == 0, "TestScopedDeferralRelease", "not completed before release");
  }
  Check(*transferred.count == 0, "TestScopedDeferralRelease", "released deferral must not auto-complete");
}

void TestWifiJoinCancellationAndState() {
  // H-20c: ConnectWithinLoop aborts promptly when generation changes.
  using clock = std::chrono::steady_clock;
  clock::time_point now = clock::time_point{};
  int scans = 0;
  int connects = 0;
  int sleeps = 0;
  int attempts = 0;
  std::atomic<uint64_t> gen{1};
  const uint64_t my_gen = 1;
  const bool connected = ConnectWithinLoop(
      [&]() { return gen.load() == my_gen; },
      []() { return false; },
      []() { return false; },
      [&]() { ++scans; },
      [&]() {
        ++connects;
        return true;
      },
      [&](std::chrono::milliseconds d) {
        now += d;
        ++sleeps;
        if (sleeps == 2) gen.fetch_add(1);
      },
      [&]() { return now; },
      now + std::chrono::seconds(20),
      attempts);
  Check(!connected, "TestWifiJoinLoopCancel", "cancelled loop must return false");
  Check(sleeps == 2 && connects == 0, "TestWifiJoinLoopCancel", "loop must exit immediately on gen bump without connecting");

  // H-20c: Leave() allows cleanup, whereas superseded Join() suppresses previous-profile rollback.
  WifiJoinLife life;
  const uint64_t gen1 = ++life.gen;
  life.joining.store(true);
  // Case 1: User calls Leave().
  life.joining.store(false);
  ++life.gen;
  Check(!life.Active(gen1), "TestWifiJoinLifeLeave", "old gen must be inactive after Leave");
  Check(life.ShouldCleanupOnCancel(), "TestWifiJoinLifeLeave", "Leave must allow cancelling join to clean up");

  // Case 2: New Join() supersedes old Join().
  const uint64_t gen2 = ++life.gen;
  life.joining.store(true);
  // Start Join 3 cleanly before incrementing gen so gen2 never sees joining=false.
  life.joining.store(true);
  const uint64_t gen3 = ++life.gen;
  Check(!life.Active(gen2) && life.Active(gen3), "TestWifiJoinLifeSupersede", "new join updates active generation");
  Check(!life.ShouldCleanupOnCancel(), "TestWifiJoinLifeSupersede", "superseded join must not undo replacing join");
}

}  // namespace

int main() {
  TestScopedComApartmentOrder();
  TestScopedDeferralAndExceptionSafety();
  TestWifiJoinCancellationAndState();
  if (failures == 0) {
    std::printf("ALL PASSED (windows_runner_test)\n");
    return 0;
  }
  std::fprintf(stderr, "%d failure(s)\n", failures);
  return 1;
}
