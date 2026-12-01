#ifndef RUNNER_BLE_STATE_H_
#define RUNNER_BLE_STATE_H_

#include <algorithm>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <stdexcept>
#include <string>

inline constexpr size_t kMaxSeenAddresses = 256;
inline constexpr size_t kMaxServed = 64;
inline constexpr size_t kMaxClients = 64;
inline constexpr size_t kMaxHeld = 64;

// Parses a hexadecimal Bluetooth address without throwing and rejects held link IDs (#379, H-20).
inline bool ParseBleHexAddress(const std::string& device, uint64_t& address) {
  if (device.empty() || device.size() > 16 || device.find('#') != std::string::npos) return false;
  for (unsigned char c : device) {
    if (!std::isxdigit(c)) return false;
  }
  try {
    size_t parsed = 0;
    address = std::stoull(device, &parsed, 16);
    return parsed == device.size();
  } catch (const std::exception&) {
    return false;
  }
}

// Tracks BLE start/stop generation and resets advertise/scan flags on matching async failure (#379, M-16).
struct BleAsyncState {
  uint64_t gen = 0;
  bool advertising = false;
  bool scanning = false;

  uint64_t BeginStart() noexcept { return ++gen; }

  uint64_t Stop() noexcept {
    advertising = false;
    scanning = false;
    return ++gen;
  }

  void MarkAdvertising(uint64_t start_gen, bool on) noexcept {
    if (start_gen == gen) advertising = on;
  }

  void MarkScanning(uint64_t start_gen, bool on) noexcept {
    if (start_gen == gen) scanning = on;
  }

  bool OnAdvertiseAborted(uint64_t start_gen) noexcept {
    if (start_gen != gen) return false;
    advertising = false;
    return true;
  }

  bool OnScanAborted(uint64_t start_gen) noexcept {
    if (start_gen != gen) return false;
    scanning = false;
    return true;
  }
};

// Bounds seen-address, address-type, and holds tables together to kMaxSeenAddresses (#379, M-16).
class BleSeenCache {
 public:
  bool Record(uint64_t address, int64_t now_ms, int type, bool holds, int64_t seen_every_ms,
              bool& news_out, bool& said_out) {
    if (seen_at_.find(address) == seen_at_.end() && seen_at_.size() >= kMaxSeenAddresses) {
      auto oldest = std::min_element(seen_at_.begin(), seen_at_.end(),
                                     [](const auto& a, const auto& b) { return a.second < b.second; });
      if (oldest != seen_at_.end()) {
        const uint64_t drop = oldest->first;
        seen_at_.erase(oldest);
        address_type_.erase(drop);
        holds_.erase(drop);
      }
    }
    address_type_[address] = type;
    auto& known = holds_[address];
    news_out = holds && !known;
    known = known || holds;
    said_out = known;
    auto it = seen_at_.find(address);
    if (!news_out && it != seen_at_.end() && now_ms - it->second < seen_every_ms) return false;
    seen_at_[address] = now_ms;
    return true;
  }

  std::optional<int> AddressType(uint64_t address) const {
    auto it = address_type_.find(address);
    if (it == address_type_.end()) return std::nullopt;
    return it->second;
  }

  size_t Size() const noexcept { return seen_at_.size(); }
  bool Contains(uint64_t address) const { return seen_at_.find(address) != seen_at_.end(); }

  void Clear() {
    seen_at_.clear();
    address_type_.clear();
    holds_.clear();
  }

 private:
  std::map<uint64_t, int64_t> seen_at_;
  std::map<uint64_t, int> address_type_;
  std::map<uint64_t, bool> holds_;
};

// Evicts one closed or idle client when the client table reaches max_clients (#379, M-16).
template <typename ClientMap>
bool EvictIdleClientIfFull(ClientMap& clients, size_t max_clients) {
  if (clients.size() < max_clients) return true;
  for (auto it = clients.begin(); it != clients.end(); ++it) {
    if (!it->second || it->second->closed || !it->second->busy) {
      if (it->second) it->second->Close();
      clients.erase(it);
      return clients.size() < max_clients;
    }
  }
  return false;
}

#endif  // RUNNER_BLE_STATE_H_
