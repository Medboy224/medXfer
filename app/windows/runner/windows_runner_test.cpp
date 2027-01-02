#include "ble_state.h"
#include "com_guard.h"
#include "single_instance.h"
#include "wifi_join_state.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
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

void TestBleAsyncResetAndBounds() {
  // H-20d & M-16: Stop() invalidates Start(), and async failure resets active generation only.
  BleAsyncState state;
  const uint64_t g1 = state.BeginStart();
  state.MarkAdvertising(g1, true);
  state.MarkScanning(g1, true);
  state.Stop();
  const uint64_t g2 = state.BeginStart();
  state.MarkAdvertising(g2, true);
  state.MarkScanning(g2, true);
  state.OnAdvertiseAborted(g1);
  state.OnScanAborted(g1);
  Check(state.advertising && state.scanning, "TestBleAsyncStaleGen", "stale gen must not clear state");
  state.OnAdvertiseAborted(g2);
  state.OnScanAborted(g2);
  Check(!state.advertising && !state.scanning, "TestBleAsyncCurrentGen", "async failures must reset state");

  // M-16: BleSeenCache caps seen_at, address_type, and holds at kMaxSeenAddresses.
  BleSeenCache cache;
  for (uint64_t i = 0; i < kMaxSeenAddresses + 25; ++i) {
    bool news = false;
    bool said = false;
    cache.Record(0x1000 + i, static_cast<int64_t>(i + 1), static_cast<int>(i % 2), i % 3 == 0,
                 1000, news, said);
  }
  Check(cache.Size() == kMaxSeenAddresses && !cache.Contains(0x1000) &&
            cache.Contains(0x1000 + kMaxSeenAddresses + 24),
        "TestBleSeenCacheBound", "cache must stay capped and evict oldest entry");

  // H-20d / M-16: ParseBleHexAddress rejects held/invalid IDs; EvictIdleClientIfFull caps clients_.
  uint64_t parsed = 0;
  Check(!ParseBleHexAddress("BluetoothLE#dev-01", parsed) && !ParseBleHexAddress("not_hex", parsed) &&
            !ParseBleHexAddress("", parsed) && ParseBleHexAddress("001122aabbcc", parsed) &&
            parsed == 0x001122aabbccULL,
        "TestParseBleHexAddress", "must reject #/invalid strings and parse 48-bit hex");
  struct FakeClient {
    bool busy = false;
    bool closed = false;
    void Close() { closed = true; }
  };
  std::map<std::string, std::shared_ptr<FakeClient>> clients;
  for (size_t i = 0; i < kMaxClients; ++i) {
    auto c = std::make_shared<FakeClient>();
    c->busy = (i != 0);
    clients["dev_" + std::to_string(i)] = c;
  }
  Check(EvictIdleClientIfFull(clients, kMaxClients) && clients.size() == kMaxClients - 1,
        "TestEvictIdleClient", "must evict one idle client at capacity");
  clients["dev_new"] = std::make_shared<FakeClient>();
  clients["dev_new"]->busy = true;
  Check(!EvictIdleClientIfFull(clients, kMaxClients), "TestEvictAllBusyClients", "must reject when all busy");
}

std::string TrimLine(const std::string& s) {
  const auto a = s.find_first_not_of(" \t\r\n");
  if (a == std::string::npos) return "";
  return s.substr(a, s.find_last_not_of(" \t\r\n") - a + 1);
}

void TestBleFireAndForgetSafety() {
  struct ThrowDef {
    std::shared_ptr<int> n = std::make_shared<int>(0);
    void Complete() {
      ++(*n);
      throw std::runtime_error("winrt");
    }
  };
  ThrowDef td;
  bool threw = false;
  try {
    ScopedDeferral<ThrowDef> g(td);
    g.CompleteNow();
    g.CompleteNow();
  } catch (...) {
    threw = true;
  }
  Check(!threw && *td.n == 1, "TestScopedDeferralCompleteNowSafe", "CompleteNow swallows & runs once");

  std::ifstream in(std::filesystem::path(__FILE__).parent_path() / "ble.cpp");
  std::vector<std::string> lines;
  for (std::string raw; std::getline(in, raw);) lines.push_back(raw);
  Check(!lines.empty(), "TestBleCppReadable", "must open ble.cpp next to test");

  int faf = 0, bad_faf = 0, raw_def = 0, scoped_def = 0;
  bool has_void_seen = false, has_faf_seen = false, has_tok = false, has_rel = false;
  for (size_t i = 0; i < lines.size(); ++i) {
    const std::string t = TrimLine(lines[i]);
    if (t.rfind("fire_and_forget Ble::", 0) == 0) {
      ++faf;
      size_t j = i;
      while (j < lines.size() && TrimLine(lines[j]).find('{') == std::string::npos) ++j;
      size_t k = j + 1;
      while (k < lines.size() && TrimLine(lines[k]).empty()) ++k;
      if (k >= lines.size() || TrimLine(lines[k]) != "try {") ++bad_faf;
    }
    if (t.find("args.GetDeferral()") != std::string::npos)
      ++(t.find("ScopedDeferral") != std::string::npos ? scoped_def : raw_def);
    has_void_seen = has_void_seen || t.find("void Ble::OnSeen(") != std::string::npos;
    has_faf_seen = has_faf_seen || t.find("fire_and_forget Ble::OnSeen(") != std::string::npos;
    has_tok = has_tok || t.find("adv_status_token_") != std::string::npos;
    has_rel = has_rel || t.find("ReleaseProvider(") != std::string::npos;
  }
  Check(faf >= 12 && bad_faf == 0, "TestBleAllFireAndForgetGuarded", "fire_and_forget must try {");
  Check(scoped_def == 4 && raw_def == 0, "TestBleScopedDeferrals", "4 GATT handlers use ScopedDeferral");
  Check(has_void_seen && !has_faf_seen, "TestBleOnSeenSynchronous", "OnSeen must be synchronous void");
  Check(has_tok && has_rel, "TestBleProviderLifecycle", "adv_status_token_ + ReleaseProvider required");
}

void TestRejoinMoves() {
  // #423: a rejoin never cuts a connection under way, nor takes back a network the user chose;
  // it joins again when Windows went elsewhere on its own (#346).
  const std::wstring ours = L"medXfer AndroidShare_8856";
  Check(RejoinMoveFor(CardNow::kConnecting, L"", ours, false) == RejoinMove::kLeaveBe, "TestRejoinMoves",
        "a connection under way must be left alone");
  Check(RejoinMoveFor(CardNow::kConnected, ours, ours, true) == RejoinMove::kStay, "TestRejoinMoves",
        "on the joined network: nothing to do");
  Check(RejoinMoveFor(CardNow::kConnected, L"AndroidShare_2391", ours, true) == RejoinMove::kUserChose, "TestRejoinMoves",
        "a network the user chose must not be taken back");
  Check(RejoinMoveFor(CardNow::kConnected, L"Home", ours, false) == RejoinMove::kTry, "TestRejoinMoves",
        "a network Windows chose on its own: joined again");
  Check(RejoinMoveFor(CardNow::kDisconnected, L"", ours, false) == RejoinMove::kTry, "TestRejoinMoves",
        "on no network: joined again");
  Check(LeaveTakesCard(CardNow::kDisconnected, L"", ours) && LeaveTakesCard(CardNow::kConnected, ours, ours),
        "TestLeaveTakesCard", "leaving takes the card back from the joined network, or from none");
  Check(!LeaveTakesCard(CardNow::kConnected, L"AndroidShare_2391", ours), "TestLeaveTakesCard",
        "leaving must not take the card from a network the user chose");
  Check(!LeaveTakesCard(CardNow::kConnecting, L"", ours), "TestLeaveTakesCard",
        "leaving must not cut a connection under way");
}

void TestStaleWifiProfileCleanupWired() {
  // #426: startup cleans leftover per-user "medXfer " profiles without touching user profiles.
  Check(ShouldDeleteStaleProfile(L"medXfer DIRECT-CY-medXfer", true, false, CardNow::kDisconnected, L""),
        "TestStaleProfilePolicy", "per-user medXfer profile when disconnected must be removed");
  Check(ShouldDeleteStaleProfile(L"medXfer AndroidShare_6677", true, false, CardNow::kConnected, L"Home"),
        "TestStaleProfilePolicy", "per-user medXfer profile when connected elsewhere must be removed");
  Check(!ShouldDeleteStaleProfile(L"medXfer DIRECT-CY-medXfer", true, false, CardNow::kConnected,
                                  L"medXfer DIRECT-CY-medXfer"),
        "TestStaleProfilePolicy", "currently connected medXfer profile must not be deleted");
  Check(!ShouldDeleteStaleProfile(L"medXfer DIRECT-CY-medXfer", true, false, CardNow::kConnecting, L""),
        "TestStaleProfilePolicy", "must not delete profiles while card is connecting");
  Check(!ShouldDeleteStaleProfile(L"medXfer DIRECT-CY-medXfer", false, false, CardNow::kDisconnected, L""),
        "TestStaleProfilePolicy", "all-users profile must never be deleted");
  Check(!ShouldDeleteStaleProfile(L"medXfer DIRECT-CY-medXfer", true, true, CardNow::kDisconnected, L""),
        "TestStaleProfilePolicy", "group-policy profile must never be deleted");
  Check(!ShouldDeleteStaleProfile(L"DIRECT-AR-medXfer", true, false, CardNow::kDisconnected, L""),
        "TestStaleProfilePolicy", "profile without exact medXfer prefix must never be deleted");
  Check(!ShouldDeleteStaleProfile(L"medXfer ", true, false, CardNow::kDisconnected, L""),
        "TestStaleProfilePolicy", "empty SSID suffix after prefix must not match");
  Check(!ShouldDeleteStaleProfile(L"medXfer", true, false, CardNow::kDisconnected, L""),
        "TestStaleProfilePolicy", "bare name without trailing space must not match");
  Check(!ShouldDeleteStaleProfile(L"medxfer DIRECT-CY-medXfer", true, false, CardNow::kDisconnected, L""),
        "TestStaleProfilePolicy", "prefix comparison must stay case-sensitive");

  auto read_all = [](const char* file) {
    std::ifstream in(std::filesystem::path(__FILE__).parent_path() / file);
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
  };
  const std::string win_cpp = read_all("flutter_window.cpp");
  const std::string join_cpp = read_all("wifi_join.cpp");
  Check(win_cpp.find("CleanupStaleWifiProfiles()") != std::string::npos, "TestStaleProfileStartup",
        "FlutterWindow::OnCreate must clean leftover per-user medXfer Wi-Fi profiles");
  Check(win_cpp.find("WM_ENDSESSION") != std::string::npos, "TestStaleProfileEndSession",
        "FlutterWindow::MessageHandler must leave joined Wi-Fi on WM_ENDSESSION");
  Check(join_cpp.find("WlanGetProfileList(") != std::string::npos &&
            join_cpp.find("ShouldDeleteStaleProfile(") != std::string::npos &&
            join_cpp.find("WLAN_PROFILE_USER") != std::string::npos &&
            join_cpp.find("WLAN_PROFILE_GROUP_POLICY") != std::string::npos,
        "TestStaleProfileImpl", "wifi_join.cpp must enumerate profiles and guard deletion with ShouldDeleteStaleProfile");
}

void TestSingleInstancePayloadAndWiring() {
  // #490: UTF-8 round-trip, flag filtering, deduplication, and payload bounds.
  const std::vector<std::string> input = {
      "--allow-firewall",
      "",
      "  C:\\Users\\test\\Desktop\\rapport \xC3\xA9t\xC3\xA9.pdf  ",
      "-v",
      "D:\\Videos\\clip 1.mp4",
      "C:\\Users\\test\\Desktop\\rapport \xC3\xA9t\xC3\xA9.pdf",
  };
  const auto encoded = EncodeSharedPathsPayload(input);
  const auto decoded = DecodeSharedPathsPayload(encoded.data(), encoded.size());
  const std::vector<std::string> expected = {
      "C:\\Users\\test\\Desktop\\rapport \xC3\xA9t\xC3\xA9.pdf",
      "D:\\Videos\\clip 1.mp4",
  };
  Check(decoded == expected, "TestSingleInstanceRoundTrip",
        "must filter flags, dedupe, and preserve spaces/UTF-8");
  Check(DecodeSharedPathsPayload(nullptr, 0).empty(), "TestSingleInstanceEmpty",
        "empty payload must decode to empty");
  Check(DecodeSharedPathsPayload(encoded.data(), kMaxSharedPayloadBytes + 1).empty(),
        "TestSingleInstanceOversize", "oversize payload must be rejected");

  std::vector<std::string> huge;
  const std::string item(2000, 'a');
  for (int i = 0; i < 200; ++i) huge.push_back(item + std::to_string(i));
  const auto bounded = EncodeSharedPathsPayload(huge);
  Check(bounded.size() <= kMaxSharedPayloadBytes && !bounded.empty() && bounded.back() == '\0',
        "TestSingleInstanceBound", "encoded payload must fit cap without splitting paths");
  const auto decoded_huge = DecodeSharedPathsPayload(bounded.data(), bounded.size());
  Check(!decoded_huge.empty() && decoded_huge.size() < huge.size() &&
            decoded_huge.back().rfind(item, 0) == 0,
        "TestSingleInstanceBoundDecode", "bounded payload must decode only complete entries");

  auto read_all = [](const char* file) {
    std::ifstream in(std::filesystem::path(__FILE__).parent_path() / file);
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
  };
  const std::string main_cpp = read_all("main.cpp");
  const std::string win_cpp = read_all("flutter_window.cpp");
  const auto fw_pos = main_cpp.find("IsFirewallAllowCommand");
  const auto mutex_pos = main_cpp.find("kSingleInstanceMutexName");
  Check(fw_pos != std::string::npos && mutex_pos != std::string::npos && fw_pos < mutex_pos &&
            main_cpp.find("WM_COPYDATA") != std::string::npos,
        "TestSingleInstanceMainOrder",
        "main.cpp must handle --allow-firewall before acquiring the single-instance mutex");
  Check(win_cpp.find("dev.medxfer.app/share") != std::string::npos &&
            win_cpp.find("WM_COPYDATA") != std::string::npos &&
            win_cpp.find("kCopyDataSharePathsMagic") != std::string::npos,
        "TestSingleInstanceWindow",
        "FlutterWindow must register dev.medxfer.app/share and handle WM_COPYDATA");
}

}  // namespace

int main() {
  TestScopedComApartmentOrder();
  TestScopedDeferralAndExceptionSafety();
  TestWifiJoinCancellationAndState();
  TestBleAsyncResetAndBounds();
  TestBleFireAndForgetSafety();
  TestRejoinMoves();
  TestStaleWifiProfileCleanupWired();
  TestSingleInstancePayloadAndWiring();
  if (failures == 0) {
    std::printf("ALL PASSED (windows_runner_test)\n");
    return 0;
  }
  std::fprintf(stderr, "%d failure(s)\n", failures);
  return 1;
}
